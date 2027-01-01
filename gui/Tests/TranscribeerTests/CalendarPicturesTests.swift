import AppKit
import Foundation
import SwiftUI
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Renders the calendar screens to PNG files for review, with invented data
/// and a fake calendar: no real calendar is read and no permission prompt
/// shows. Runs only when `TRANSCRIBEER_CALENDAR_PICTURES` names an output
/// folder:
///
///     TRANSCRIBEER_CALENDAR_PICTURES=/tmp/pictures swift test --filter CalendarPicturesTests
@MainActor
@Suite(.enabled(if: CalendarPicturesFolder.url != nil))
struct CalendarPicturesTests {
    static var outputFolder: URL? { CalendarPicturesFolder.url }

    enum Language: String, CaseIterable {
        case en, he
    }

    enum Scheme: String, CaseIterable {
        case light, dark
    }

    @Test("Render every calendar screen in light and dark, English and Hebrew")
    func renderAll() async throws {
        let folder = try #require(Self.outputFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for language in Language.allCases {
            let sample = PictureSample(language)
            for scheme in Scheme.allCases {
                let suffix = "\(scheme.rawValue)-\(language.rawValue)"
                try await render(sample.noMatchPage(), scheme, folder, "no-match-\(suffix)")
                try await render(sample.suggestionsPanel(), scheme, folder, "suggestions-\(suffix)")
                try await render(sample.matchedPage(), scheme, folder, "matched-\(suffix)")
                try await render(sample.matchedCardWithPreview(), scheme, folder, "matched-summary-context-\(suffix)")
                try await render(sample.pickedPanel(), scheme, folder, "picked-\(suffix)")
                try await render(sample.pickedPanel(showList: true), scheme, folder, "picked-list-\(suffix)")
                try await render(sample.permissionPanel(denied: false), scheme, folder, "permission-request-\(suffix)")
                try await render(sample.permissionPanel(denied: true), scheme, folder, "no-permission-\(suffix)")
                try await render(sample.noEventsPanel(), scheme, folder, "no-events-\(suffix)")
            }
            sample.remove()
        }
    }

    private func render(_ view: AnyView, _ scheme: Scheme, _ folder: URL, _ name: String) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, scheme == .dark ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = hosting.appearance
        window.contentView = hosting
        // Let onAppear, .task and the layout run.
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        let size = hosting.fittingSize
        window.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }
}

enum CalendarPicturesFolder {
    static let url = ProcessInfo.processInfo.environment["TRANSCRIBEER_CALENDAR_PICTURES"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
}

// MARK: - Sample data

/// Invented sessions and events for the pictures.
@MainActor
private final class PictureSample {
    let language: CalendarPicturesTests.Language
    let root: URL
    let recordingStart: Date
    let events: [CalendarEvent]

    init(_ language: CalendarPicturesTests.Language) {
        self.language = language
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-pictures-\(UUID().uuidString)", isDirectory: true)
        var components = DateComponents(year: 2026, month: 11, day: 9, hour: 14, minute: 2)
        components.calendar = Calendar.current
        recordingStart = components.date ?? Date()
        events = Self.events(language, day: recordingStart)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private var isHebrew: Bool { language == .he }

    // MARK: Screens

    func noMatchPage() -> AnyView {
        let folder = session(name: isHebrew ? "סנכרון מוצר" : "Product sync")
        return page(folder, provider: FakeCalendarProvider(state: .authorized, events: events))
    }

    func matchedPage() -> AnyView {
        let folder = matchedSession()
        return page(folder, provider: FakeCalendarProvider(state: .authorized, events: events))
    }

    func matchedCardWithPreview() -> AnyView {
        let model = SessionCalendarModel(folder: matchedSession(), hooks: hooks(.authorized))
        return AnyView(SessionMeetingContextCard(model: model, previewExpanded: true).padding(20).frame(width: 720))
    }

    func suggestionsPanel() async -> AnyView {
        let model = SessionCalendarModel(folder: session(name: ""), hooks: hooks(.authorized))
        await model.open()
        return panel(model)
    }

    /// After a pick on a session the user named: the name offer and the automatic-match offer.
    func pickedPanel(showList: Bool = false) async -> AnyView {
        let defaults = UserDefaults(suiteName: "pictures-\(UUID().uuidString)") ?? .standard
        let folder = session(name: isHebrew ? "הערות שלי" : "My notes")
        let model = SessionCalendarModel(folder: folder, hooks: hooks(.authorized), defaults: defaults)
        await model.open()
        if let first = model.suggestions.first { model.pick(first) }
        if showList { model.showEventList(true) }
        return panel(model)
    }

    func permissionPanel(denied: Bool) async -> AnyView {
        let model = SessionCalendarModel(
            folder: session(name: ""),
            hooks: hooks(denied ? .denied : .notDetermined),
        )
        await model.open()
        return panel(model)
    }

    func noEventsPanel() async -> AnyView {
        let provider = FakeCalendarProvider(state: .authorized, events: [], googleAccount: false)
        let model = SessionCalendarModel(folder: session(name: ""), hooks: .init(provider: provider))
        await model.open()
        return panel(model)
    }

    // MARK: Building blocks

    private func hooks(_ state: CalendarAccessState) -> SessionCalendarHooks {
        SessionCalendarHooks(provider: FakeCalendarProvider(state: state, events: events))
    }

    /// The panel as it shows in its popover.
    private func panel(_ model: SessionCalendarModel) -> AnyView {
        AnyView(
            CalendarSuggestionsPanel(model: model)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
                .padding(20),
        )
    }

    private func page(_ folder: URL, provider: FakeCalendarProvider) -> AnyView {
        let detail = SessionManager.sessionDetail(folder)
        return AnyView(
            PicturePage(detail: detail, folder: folder, hooks: SessionCalendarHooks(provider: provider))
                .frame(width: 760),
        )
    }

    private func session(name: String) -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        SessionManager.setRecordingTimes(
            folder,
            startedAt: recordingStart,
            endedAt: recordingStart.addingTimeInterval(39 * 60),
        )
        if !name.isEmpty { SessionManager.setName(folder, name) }
        try? "## Summary".write(to: folder.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        return folder
    }

    private func matchedSession() -> URL {
        let folder = session(name: "")
        if let event = events.first { SessionManager.chooseCalendarEvent(folder, event) }
        let added = isHebrew ? "דנה לוי" : "Dana Levi"
        SessionManager.setPeopleEdits(folder, .init(added: [added], removed: ["guest@example.org"]))
        return folder
    }

    // MARK: Events

    private static func events(_ language: CalendarPicturesTests.Language, day: Date) -> [CalendarEvent] {
        let hebrew = language == .he
        let start = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: day) ?? day
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        func guest(_ en: String, _ he: String, _ email: String, _ status: CalendarEvent.ResponseStatus)
            -> CalendarEvent.Attendee {
            .init(name: hebrew ? he : en, email: email, status: status)
        }
        let launchGuests = [
            guest("Noa Ben-David", "נועה בן דוד", "noa@example.com", .accepted),
            guest("Lior Katz", "ליאור כץ", "lior@example.com", .declined),
            guest("Omer Tal", "עומר טל", "omer@example.com", .tentative),
            guest("Maya Cohen", "מאיה כהן", "maya@example.com", .pending),
            CalendarEvent.Attendee(name: nil, email: "guest@example.org", status: .pending),
        ]
        let agenda = hebrew
            ? "סקירת רשימת המשימות להשקה.\nהחלטה על תאריך השחרור.\nחלוקת אחריות בין הצוותים."
            : "Review the launch checklist.\nDecide the release date.\nSplit the open tasks between the teams."
        let forumGuests = (1...12).map { CalendarEvent.Attendee(name: "P\($0)", email: nil, status: .accepted) }
        let work = hebrew ? "עבודה" : "Work"
        func event(
            _ title: (en: String, he: String),
            _ span: (from: Double, to: Double),
            _ id: String,
            _ status: CalendarEvent.ResponseStatus,
            _ attendees: [CalendarEvent.Attendee],
        ) -> CalendarEvent {
            CalendarEvent(
                title: hebrew ? title.he : title.en,
                start: at(span.from),
                end: at(span.to),
                isAllDay: false,
                calendarTitle: work,
                externalID: id,
                organizerEmail: nil,
                selfStatus: status,
                attendees: attendees,
            )
        }
        let launch = CalendarEvent(
            title: hebrew ? "תכנון השקה" : "Launch planning",
            start: at(0),
            end: at(45),
            isAllDay: false,
            calendarTitle: work,
            externalID: "evt-launch",
            organizerEmail: "noa@example.com",
            selfStatus: .accepted,
            attendees: launchGuests,
            organizerName: hebrew ? "נועה בן דוד" : "Noa Ben-David",
            location: hebrew ? "חדר 3" : "Room 3",
            agenda: agenda,
        )
        let maya = guest("Maya Cohen", "מאיה כהן", "maya@example.com", .accepted)
        let omer = guest("Omer Tal", "עומר טל", "omer@example.com", .accepted)
        let dayStart = Calendar.current.startOfDay(for: day)
        let offsite = CalendarEvent(
            title: hebrew ? "יום גיבוש" : "Company offsite",
            start: dayStart,
            end: dayStart.addingTimeInterval(24 * 60 * 60),
            isAllDay: true,
            calendarTitle: hebrew ? "חברה" : "Company",
            externalID: "evt-offsite",
            organizerEmail: nil,
            selfStatus: .accepted,
            attendees: [],
        )
        return [
            launch,
            event(("Design forum", "פורום עיצוב"), (0, 60), "evt-forum", .tentative, forumGuests),
            event(("1:1 with Maya", "שיחה אישית עם מאיה"), (50, 80), "evt-one", .accepted, [maya]),
            event(("Team lunch", "ארוחת צהריים צוותית"), (-90, -30), "evt-lunch", .declined, [omer]),
            offsite,
        ]
    }
}

/// The top of the session page, as `SessionDetailView` lays it out.
private struct PicturePage: View {
    let detail: SessionDetail
    let folder: URL
    let hooks: SessionCalendarHooks
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SessionHeaderView(
                detail: detail,
                folder: folder,
                calendarHooks: hooks,
                name: $name,
                onSubmitName: {},
                onTranscribe: { _ in },
            )
        }
        .padding(.vertical, 20)
        .pageColumn()
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { name = detail.name }
    }
}
