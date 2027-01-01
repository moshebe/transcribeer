import Foundation
import Testing
@testable import TranscribeerApp

/// Ranking for the "Find calendar event" panel. Times are minutes after
/// `CalendarEventMatcherTests.at(0)`; the recording runs 0 to 30 unless a
/// test says otherwise.
struct CalendarSuggestionsTests {
    private static func event(
        _ title: String,
        from start: Double,
        to end: Double,
        status: CalendarEvent.ResponseStatus = .accepted,
        attendees: Int = 1,
        allDay: Bool = false,
    ) -> CalendarEvent {
        CalendarEventMatcherTests.event(
            title, from: start, to: end, status: status, attendees: attendees, allDay: allDay,
        )
    }

    private static func at(_ minutes: Double) -> Date {
        CalendarEventMatcherTests.at(minutes)
    }

    private static func recording(_ from: Double = 0, _ to: Double = 30) -> DateInterval {
        DateInterval(start: at(from), end: at(to))
    }

    private static func rank(
        _ events: [CalendarEvent],
        _ recording: DateInterval = recording(),
    ) -> [CalendarSuggestion] {
        CalendarSuggestions.rank(events, recording: recording)
    }

    private static func titles(_ events: [CalendarEvent], _ recording: DateInterval = recording()) -> [String] {
        CalendarSuggestions.rank(events, recording: recording).map(\.event.title)
    }

    @Test("Most overlap comes first, then events near the recording by distance")
    func overlapThenDistance() {
        let events = [
            Self.event("Later", from: 50, to: 60),
            Self.event("Short overlap", from: 25, to: 40),
            Self.event("Full overlap", from: 0, to: 30),
            Self.event("Just before", from: -20, to: -5),
        ]
        #expect(Self.titles(events) == ["Full overlap", "Short overlap", "Just before", "Later"])
    }

    @Test("Two events at the same time: the accepted one wins, then the one with fewer guests")
    func doubleBooking() {
        let accepted = [
            Self.event("Forum", from: 0, to: 30, status: .tentative, attendees: 2),
            Self.event("1:1", from: 0, to: 30, attendees: 8),
        ]
        #expect(Self.titles(accepted) == ["1:1", "Forum"])

        let smaller = [Self.event("Forum", from: 0, to: 30, attendees: 12), Self.event("1:1", from: 0, to: 30)]
        #expect(Self.titles(smaller) == ["1:1", "Forum"])
        let ranked = CalendarSuggestions.rank(smaller, recording: Self.recording())
        let verdict = CalendarSuggestions.verdict(for: ranked)
        #expect(verdict?.isSuggested == true)
        #expect(verdict?.reason.contains("fewer guests") == true)
    }

    @Test("A tie the rules cannot break is not suggested")
    func unresolvedTie() {
        let events = [Self.event("A", from: 0, to: 30), Self.event("B", from: 0, to: 30)]
        let verdict = CalendarSuggestions.verdict(for: CalendarSuggestions.rank(events, recording: Self.recording()))
        #expect(verdict?.isSuggested == false)
        #expect(verdict?.reason.contains("Two events") == true)
    }

    @Test("All-day events go last and declined events go below the others")
    func allDayAndDeclined() {
        let events = [
            Self.event("Holiday", from: -600, to: 840, allDay: true),
            Self.event("Declined sync", from: 0, to: 30, status: .declined),
            Self.event("Nearby", from: 40, to: 70),
            Self.event("Meeting", from: 5, to: 25),
        ]
        let ranked = CalendarSuggestions.rank(events, recording: Self.recording())
        #expect(ranked.map(\.event.title) == ["Meeting", "Nearby", "Declined sync", "Holiday"])
        #expect(ranked.map(\.group) == [.overlapping, .near, .declined, .allDay])
    }

    @Test("Only declined or all-day events: listed, but none is suggested")
    func onlyWeakEvents() {
        let declined = Self.rank([Self.event("X", from: 0, to: 30, status: .declined)])
        #expect(CalendarSuggestions.verdict(for: declined)?.isSuggested == false)
        let allDay = Self.rank([Self.event("Y", from: -60, to: 900, allDay: true)])
        #expect(CalendarSuggestions.verdict(for: allDay)?.isSuggested == false)
    }

    @Test("A recording that started early suggests the event that starts after it")
    func startedEarly() throws {
        // Recording 0 to 8, the event starts at 10.
        let ranked = Self.rank([Self.event("Standup", from: 10, to: 25)], Self.recording(0, 8))
        let first = try #require(ranked.first)
        #expect(first.group == .near)
        #expect(first.isAfterRecording)
        #expect(CalendarSuggestions.gapText(first) == "starts 2 min after the recording")
        #expect(CalendarSuggestions.verdict(for: ranked)?.isSuggested == true)
    }

    @Test("A recording that started late still matches the event it overlaps")
    func startedLate() throws {
        // The event is 0 to 30; the recording started at 20 and ran to 45.
        let ranked = CalendarSuggestions.rank(
            [Self.event("Review", from: 0, to: 30), Self.event("Next", from: 50, to: 80)],
            recording: Self.recording(20, 45),
        )
        let first = try #require(ranked.first)
        #expect(first.event.title == "Review")
        #expect(first.overlap == 10 * 60)
        #expect(CalendarSuggestions.percent(first.overlapShare) == "40%")
    }

    @Test("An event that ended before the recording says so")
    func endedBefore() throws {
        let first = try #require(Self.rank([Self.event("Sync", from: -30, to: -10)]).first)
        #expect(!first.isAfterRecording)
        #expect(CalendarSuggestions.gapText(first) == "ended 10 min before the recording")
    }

    @Test("No events: an empty list and no verdict")
    func noEvents() {
        #expect(CalendarSuggestions.rank([], recording: Self.recording()).isEmpty)
        #expect(CalendarSuggestions.verdict(for: []) == nil)
    }

    @Test("Search windows: near, wide, and a whole other day")
    func searchWindows() throws {
        let recording = Self.recording()
        let near = CalendarSuggestions.searchWindow(for: recording, scope: .near)
        #expect(near.start == recording.start - CalendarSuggestions.nearMargin)
        let wide = CalendarSuggestions.searchWindow(for: recording, scope: .wide)
        #expect(wide.end == recording.end + CalendarSuggestions.wideMargin)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day = try #require(SessionManagerDate.parse("2026-11-05T15:20:00Z"))
        let window = CalendarSuggestions.searchWindow(for: recording, scope: .day(day), calendar: calendar)
        #expect(window.start == SessionManagerDate.parse("2026-11-05T00:00:00Z"))
        #expect(window.duration == 24 * 60 * 60)
    }

    @Test("Another day lists events in time order, all-day last, with no suggestion")
    func otherDayOrder() {
        let events = [
            Self.event("Afternoon", from: 300, to: 330),
            Self.event("Holiday", from: -600, to: 840, allDay: true),
            Self.event("Morning", from: 60, to: 90),
        ]
        let ranked = CalendarSuggestions.rank(events, recording: Self.recording(), scope: .day(Self.at(0)))
        #expect(ranked.map(\.event.title) == ["Morning", "Afternoon", "Holiday"])
        #expect(CalendarSuggestions.verdict(for: ranked, scope: .day(Self.at(0)))?.isSuggested == false)
    }

    @Test("The first event's reason names how much of the recording it covers")
    func overlapReason() {
        let ranked = CalendarSuggestions.rank(
            [Self.event("Main", from: 0, to: 27), Self.event("Other", from: 20, to: 60)],
            recording: Self.recording(),
        )
        let verdict = CalendarSuggestions.verdict(for: ranked)
        let reason = "It covers 90% of the recording, more than any other event."
        #expect(verdict == .init(isSuggested: true, reason: reason))
    }
}

/// ISO dates for tests.
enum SessionManagerDate {
    static func parse(_ iso: String) -> Date? {
        ISO8601DateFormatter().date(from: iso)
    }
}
