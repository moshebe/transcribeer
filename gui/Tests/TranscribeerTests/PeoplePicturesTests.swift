import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

/// Renders the people filter, "Edit People" and "Match Past Meetings" to PNG
/// files for review, with invented data. Runs only when
/// `TRANSCRIBEER_PEOPLE_PICTURES` names an output folder.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TRANSCRIBEER_PEOPLE_PICTURES"] != nil))
struct PeoplePicturesTests {
    private static let meetings = [
        [PersonRef(name: "misha@example.com"), PersonRef(name: "dana.levi@example.com"), PersonRef(name: "Gil")],
        [PersonRef(name: "Michael Tal", email: "misha@example.com"), PersonRef(name: "Dana Levi")],
        [PersonRef(name: "gil.cohen@example.com"), PersonRef(name: "רות כהן", email: "ruth@example.com")],
        [PersonRef(name: "Sam Tal", email: "sam@one.example"), PersonRef(name: "Sam Tal", email: "sam@two.example")],
        [PersonRef(name: "x42@example.com"), PersonRef(name: "maya@example.com")],
    ]
    private static let book = PeopleBook(meetings: meetings)

    nonisolated private static func event(_ title: String, _ start: Date) -> CalendarEvent {
        CalendarEvent(
            title: title,
            start: start,
            end: start.addingTimeInterval(3_600),
            isAllDay: false,
            calendarTitle: "Work",
            externalID: title,
            organizerEmail: nil,
            selfStatus: .accepted,
            attendees: [.init(name: "Dana Levi", email: "dana@example.com", status: .accepted)],
        )
    }

    @Test func render() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["TRANSCRIBEER_PEOPLE_PICTURES"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("people-pictures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let peopleRoot = root.appendingPathExtension("people")
        defer { try? FileManager.default.removeItem(at: peopleRoot) }
        for (index, people) in Self.meetings.enumerated() {
            let dir = peopleRoot.appendingPathComponent("m\(index)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let guests = people.map { ["name": $0.name ?? "", "email": $0.email ?? ""] }
            SessionManager.writeMeta(dir, ["calendar_event": ["title": "Plan", "attendees": guests]])
        }
        let day = Date(timeIntervalSince1970: 1_780_000_000)
        let names = ["Weekly sync", "סנכרון שבועי", "", "Roadmap"]
        for (index, name) in names.enumerated() {
            let dir = root.appendingPathComponent("s\(index)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let start = day.addingTimeInterval(Double(index) * 86_400)
            let length: Double = index == 3 ? 60 : 3_000
            SessionManager.setRecordingTimes(dir, startedAt: start, endedAt: start.addingTimeInterval(length))
            if !name.isEmpty { SessionManager.setName(dir, name) }
        }
        for dark in [false, true] {
            let options = HistoryFilter().peopleOptions(Self.book, limit: 12)
            let panel = HistoryFilterPanel(
                filter: .constant(HistoryFilter()),
                isExpanded: .constant(true),
                tagOptions: ["1:1", "Interview"],
                peopleOptions: options.shown,
                morePeople: options.more,
                duplicates: Self.book.suggestions.count,
                onEditPeople: {},
            ).frame(width: 260)
            try await save(AnyView(panel), dark, folder, "filter")
            let page = SettingsPageView(page: .people) {
                PeopleSettingsView(sessionsDir: peopleRoot.path, directory: PeopleDirectory())
            }
            try await save(AnyView(page.frame(width: 710, height: 620)), dark, folder, "people")
            let model = PastMeetingsModel(
                sessionsDir: root.path,
                events: { window in [Self.event("Plan / תכנון", window.start)] },
                isInUse: { _ in false },
            )
            try await save(AnyView(PastMeetingsSheet(model: model)), dark, folder, "past")
            model.apply()
            try await save(AnyView(PastMeetingsSheet(model: model)), dark, folder, "past-again")
            await model.undo()
        }
    }

    private func save(_ view: AnyView, _ dark: Bool, _ folder: URL, _ name: String) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        for _ in 0..<8 {
            window.setContentSize(hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        window.contentView = nil
    }
}
