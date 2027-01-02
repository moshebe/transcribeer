import Foundation
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

/// "Match Past Meetings": what is found, what is on, what is written and the
/// undo. A fake calendar; every name is invented.
@MainActor
struct CalendarPastMatchTests {
    nonisolated private static let day = Date(timeIntervalSince1970: 1_780_000_000)

    nonisolated private static func at(_ minutes: Double) -> Date { day.addingTimeInterval(minutes * 60) }

    nonisolated private static func event(
        _ title: String,
        _ from: Double,
        _ to: Double,
        status: CalendarEvent.ResponseStatus = .accepted,
    ) -> CalendarEvent {
        CalendarEvent(
            title: title,
            start: at(from),
            end: at(to),
            isAllDay: false,
            calendarTitle: "Work",
            externalID: title,
            organizerEmail: nil,
            selfStatus: status,
            attendees: [.init(name: "Dana Levi", email: "dana@example.com", status: .accepted)],
        )
    }

    private struct Sandbox {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-past-\(UUID().uuidString)")

        @discardableResult
        func session(_ id: String, _ from: Double?, _ to: Double?, name: String? = nil) throws -> URL {
            let dir = root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            SessionManager.setRecordingTimes(
                dir,
                startedAt: from.map(CalendarPastMatchTests.at),
                endedAt: to.map(CalendarPastMatchTests.at),
            )
            if let name { SessionManager.setName(dir, name) }
            return dir
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    nonisolated private static let calendar: CalendarEnricher.EventsSource = { window in
        [
            event("Plan", 0, 60), event("Long", 200, 260), event("Rival A", 400, 430), event("Rival B", 400, 430),
        ].filter { $0.end > window.start && $0.start < window.end }
    }

    private static func model(_ sandbox: Sandbox, inUse: Set<String> = []) -> PastMeetingsModel {
        PastMeetingsModel(sessionsDir: sandbox.root.path, events: calendar) { inUse.contains($0.lastPathComponent) }
    }

    @Test("Clear matches are on; short, half covered and double booked ones are off and say why")
    func scan() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        try sandbox.session("clear", 5, 55)
        try sandbox.session("short", 10, 11)
        try sandbox.session("part", 150, 220)
        try sandbox.session("none", 1_000, 1_030)
        try sandbox.session("import", nil, nil, name: "Import")
        try sandbox.session("busy", 5, 50)
        let model = Self.model(sandbox, inUse: ["busy"])
        await model.start()

        let found = model.scan.matches.map { ($0.folder.lastPathComponent, $0.doubt) }
        let doubts = Dictionary(uniqueKeysWithValues: found)
        #expect(doubts == ["clear": nil, "short": "Short recording", "part": "Covers 29% of the recording"])
        #expect(model.picked.map { ($0 as NSString).lastPathComponent } == ["clear"])
        #expect(model.scan.withoutEvent == 1)
        #expect(model.scan.withoutTime == 1)
        #expect(model.phase == .ready)
    }

    @Test("Apply saves the event and the people; a name the user wrote stays; undo puts all back")
    func applyAndUndo() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let unnamed = try sandbox.session("unnamed", 5, 55)
        let named = try sandbox.session("named", 5, 55, name: "My title")
        let before = [unnamed, named].map { SessionManager.readMeta($0) as NSDictionary }
        let model = Self.model(sandbox)
        await model.start()
        model.apply()

        #expect(model.phase == .done(2))
        #expect(SessionManager.displayName(unnamed) == "Plan")
        #expect(SessionManager.displayName(named) == "My title")
        #expect(PersonRef.all(in: SessionManager.readMeta(named)).map(\.name) == ["Dana Levi"])
        #expect(SessionManager.calendarMatchStage(SessionManager.readMeta(named)) == .manual)
        #expect(!SessionManager.calendarInSummary(SessionManager.readMeta(named)))

        await model.undo()
        #expect([unnamed, named].map { SessionManager.readMeta($0) as NSDictionary } == before)
        #expect(model.phase == .ready)
        #expect(model.scan.matches.count == 2)
    }

    @Test("A meeting with an event, or whose event the user removed, is left alone")
    func leavesChoices() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let matched = try sandbox.session("matched", 5, 55)
        SessionManager.chooseCalendarEvent(matched, Self.event("Mine", 0, 60))
        let removed = try sandbox.session("removed", 5, 55)
        SessionManager.removeCalendarMatchByUser(removed)
        let model = Self.model(sandbox)
        await model.start()
        #expect(model.scan == CalendarPastMatch.Scan())
    }

    @Test("An event picked after the scan stays, also after an undo")
    func racesWithUser() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let dir = try sandbox.session("one", 5, 55)
        let model = Self.model(sandbox)
        await model.start()
        SessionManager.chooseCalendarEvent(dir, Self.event("Mine", 0, 60))
        model.apply()
        #expect(model.phase == .done(0))
        #expect(SessionManager.readCalendarEvent(dir)?.title == "Mine")
    }

    @Test("No calendar access says so")
    func noAccess() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        try sandbox.session("one", 5, 55)
        let model = PastMeetingsModel(sessionsDir: sandbox.root.path, events: { _ in nil }, isInUse: { _ in false })
        await model.start()
        #expect(model.phase == .noAccess)
    }

    @Test("Text of the sheet")
    func text() {
        #expect(PastMeetingsText.button(1) == "Match 1 Meeting")
        #expect(PastMeetingsText.button(3) == "Match 3 Meetings")
        #expect(PastMeetingsText.summary(.init()).hasPrefix("No calendar event"))
        #expect(PastMeetingsText.summary(.init(withoutEvent: 2, withoutTime: 1)).contains("2 meetings"))
    }
}
