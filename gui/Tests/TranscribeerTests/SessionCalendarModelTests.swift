import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// A calendar with fixed events and a fixed permission answer. Tests never
/// read the real calendar or show the system prompt.
final class FakeCalendarProvider: CalendarProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var state: CalendarAccessState
    private let grant: Bool
    let events: [CalendarEvent]
    let googleAccount: Bool
    private(set) var requestCount = 0

    init(state: CalendarAccessState, grant: Bool = true, events: [CalendarEvent] = [], googleAccount: Bool = true) {
        self.state = state
        self.grant = grant
        self.events = events
        self.googleAccount = googleAccount
    }

    func accessState() async -> CalendarAccessState {
        lock.withLock { state }
    }

    func requestAccess() async -> Bool {
        lock.withLock {
            requestCount += 1
            state = grant ? .authorized : .denied
            return grant
        }
    }

    func events(in window: DateInterval) async -> [CalendarEvent]? {
        lock.withLock { state == .authorized ? events.filter { $0.end > window.start && $0.start < window.end } : nil }
    }

    func hasGoogleAccount() async -> Bool { googleAccount }
}

@MainActor
struct SessionCalendarModelTests {
    private static func session(startMinute: Double = 0, endMinute: Double = 40) throws -> URL {
        let dir = try CalendarChoiceTests.makeSessionDir()
        SessionManager.setRecordingTimes(
            dir,
            startedAt: CalendarEventMatcherTests.at(startMinute),
            endedAt: CalendarEventMatcherTests.at(endMinute),
        )
        return dir
    }

    private static func defaults() -> UserDefaults {
        let name = "calendar-model-tests-\(UUID().uuidString)"
        return UserDefaults(suiteName: name) ?? .standard
    }

    private static let events = [
        CalendarChoiceTests.picked,
        CalendarEventMatcherTests.event("Forum", from: 0, to: 60, attendees: 20),
    ]

    @Test("First press without access explains, then asks; a grant lists the events")
    func permissionThenEvents() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let provider = FakeCalendarProvider(state: .notDetermined, events: Self.events)
        let model = SessionCalendarModel(folder: dir, hooks: .init(provider: provider), defaults: Self.defaults())

        await model.open()
        #expect(model.phase == .askPermission)
        #expect(provider.requestCount == 0)

        await model.allowAccess()
        #expect(model.phase == .loaded)
        #expect(model.suggestions.first?.event.title == "Launch planning")
        #expect(model.verdict?.isSuggested == true)
    }

    @Test("After a pick the panel shows only the chosen event until the user asks for the list")
    func listHiddenAfterPick() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let hooks = SessionCalendarHooks(provider: FakeCalendarProvider(state: .authorized, events: Self.events))
        let model = SessionCalendarModel(folder: dir, hooks: hooks, defaults: Self.defaults())
        await model.open()
        #expect(model.showsEventList)

        try model.pick(#require(model.suggestions.first))
        #expect(!model.showsEventList)
        model.showEventList(true)
        #expect(model.showsEventList)
        model.showEventList(false)
        #expect(!model.showsEventList)

        // Opening the panel again on a matched session starts with the chosen event.
        let reopened = SessionCalendarModel(folder: dir, hooks: hooks, defaults: Self.defaults())
        await reopened.open()
        #expect(!reopened.showsEventList)

        model.removeMatch()
        #expect(model.showsEventList)
        model.showEventList(false)
        #expect(model.showsEventList, "without an event the list stays")
        model.undoLast()
        #expect(!model.showsEventList)
    }

    @Test("Denied access shows the settings state")
    func denied() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(provider: FakeCalendarProvider(state: .notDetermined, grant: false)),
            defaults: Self.defaults(),
        )
        await model.open()
        await model.allowAccess()
        #expect(model.phase == .denied)

        let already = SessionCalendarModel(
            folder: dir,
            hooks: .init(provider: FakeCalendarProvider(state: .denied)),
            defaults: Self.defaults(),
        )
        await already.open()
        #expect(already.phase == .denied)
    }

    @Test("No events and no Google account: an empty list with the account hint")
    func noEvents() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(provider: FakeCalendarProvider(state: .authorized, googleAccount: false)),
            defaults: Self.defaults(),
        )
        await model.open()
        #expect(model.phase == .loaded)
        #expect(model.suggestions.isEmpty)
        #expect(!model.hasGoogleAccount)
    }

    @Test("A wider search finds an event the recording time misses")
    func widerSearch() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let late = CalendarEventMatcherTests.event("Evening sync", from: 150, to: 180)
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(provider: FakeCalendarProvider(state: .authorized, events: [late])),
            defaults: Self.defaults(),
        )
        await model.open()
        #expect(model.suggestions.isEmpty)
        await model.load(scope: .wide)
        #expect(model.suggestions.map(\.event.title) == ["Evening sync"])
    }

    @Test("A pick saves the event as the user's, offers the automatic match once, and undo reverts it")
    func pickAndUndo() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = Self.defaults()
        var changes = 0
        var enabled = false
        let hooks = SessionCalendarHooks(
            provider: FakeCalendarProvider(state: .authorized, events: Self.events),
            enableAutoMatch: { enabled = true },
            metaChanged: { changes += 1 },
        )
        let model = SessionCalendarModel(folder: dir, hooks: hooks, defaults: defaults)
        await model.open()
        let first = try #require(model.suggestions.first)

        model.pick(first)
        #expect(model.stage == .user)
        #expect(model.event?.title == "Launch planning")
        #expect(model.inSummary)
        #expect(model.offerAutoMatch)
        #expect(model.nameOffer == nil)
        #expect(changes == 1)
        #expect(SessionManager.readMeta(dir)["name"] as? String == "Launch planning")

        model.answerAutoMatchOffer(enable: true)
        #expect(enabled)
        let again = SessionCalendarModel(folder: dir, hooks: hooks, defaults: defaults)
        await again.open()
        try again.pick(#require(again.suggestions.last))
        #expect(!again.offerAutoMatch)

        again.undoLast()
        #expect(again.event?.title == "Launch planning")
    }

    @Test("A pick on a session the user named offers the title; remove and undo work")
    func nameOfferAndRemove() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        SessionManager.setName(dir, "My own name")
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(
                provider: FakeCalendarProvider(state: .authorized, events: Self.events),
                autoMatchEnabled: true,
            ),
            defaults: Self.defaults(),
        )
        await model.open()
        try model.pick(#require(model.suggestions.first))
        #expect(model.nameOffer == "Launch planning")
        #expect(!model.offerAutoMatch)
        #expect(SessionManager.readMeta(dir)["name"] as? String == "My own name")

        model.removeMatch()
        #expect(model.event == nil)
        #expect(model.undo?.label == "Undo Remove")
        model.undoLast()
        #expect(model.event?.title == "Launch planning")
    }

    @Test("Undo Match keeps a person and a title that the user typed after the match")
    func undoKeepsLaterEdits() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(
                provider: FakeCalendarProvider(state: .authorized, events: Self.events),
                autoMatchEnabled: true,
            ),
            defaults: Self.defaults(),
        )
        await model.open()
        try model.pick(#require(model.suggestions.first))
        model.addPerson("Omer Tal")
        SessionManager.setName(dir, "My better title")
        model.undoLast()

        let meta = SessionManager.readMeta(dir)
        #expect(model.event == nil)
        #expect(meta["name"] as? String == "My better title")
        #expect(meta["name_source"] as? String == SessionNameSource.user.rawValue)
        #expect(model.people.map(\.name).contains("Omer Tal"))
    }

    @Test("After a change on a session with a summary, Summarize Again is offered, never started")
    func summarizeOffer() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "## Summary".write(to: dir.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        var started = false
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(
                provider: FakeCalendarProvider(state: .authorized, events: Self.events),
                summarizeAgain: { started = true },
            ),
            defaults: Self.defaults(),
        )
        await model.open()
        try model.pick(#require(model.suggestions.first))
        #expect(model.offerSummarizeAgain)
        #expect(!started)
        model.summarizeAgain()
        #expect(started)
    }

    @Test("Add, rename and remove people; the preview shows what the summary gets")
    func people() async throws {
        let dir = try Self.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SessionCalendarModel(
            folder: dir,
            hooks: .init(provider: FakeCalendarProvider(state: .authorized, events: Self.events)),
            defaults: Self.defaults(),
        )
        await model.open()
        try model.pick(#require(model.suggestions.first))

        model.addPerson("  Omer Tal ")
        model.addPerson("omer tal")
        let noa = try #require(model.people.first)
        model.renamePerson(noa, to: "Noa B.")
        let guest = try #require(model.people.first { $0.email == "guest@example.org" })
        model.removePerson(guest)
        let added = try #require(model.people.last)
        model.renamePerson(added, to: "Omer T.")

        #expect(model.people.map(\.name) == ["Noa B.", "lior@example.com", "Omer T."])
        let preview = try #require(model.summaryPreview)
        #expect(preview.contains("- Noa B.\n- Omer T."))
        #expect(!preview.contains("@"))
    }

    @Test("An old session without recording times uses the folder date and the audio length")
    func oldSessionWindow() throws {
        let dir = try CalendarChoiceTests.makeSessionDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let window = SessionCalendarModel.recordingWindow(dir)
        #expect(window.duration == 60)
        #expect(abs(window.start.timeIntervalSinceNow) < 60)
    }
}
