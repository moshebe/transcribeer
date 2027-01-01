import Foundation

/// One event in the "Find calendar event" list.
struct CalendarSuggestion: Equatable, Identifiable {
    enum Group: Int, Comparable {
        /// Overlaps the recording.
        case overlapping
        /// Near the recording, but no overlap: the recording started early or late.
        case near
        /// The user declined it.
        case declined
        /// All day: a holiday or an out-of-office block, seldom the meeting.
        case allDay

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let event: CalendarEvent
    let group: Group
    /// Seconds of the recording the event covers.
    let overlap: TimeInterval
    /// Share of the recording the event covers, from 0 to 1.
    let overlapShare: Double
    /// Seconds between the event and the recording when they do not overlap.
    let gap: TimeInterval
    /// The event starts after the recording ended (the recording started early).
    let isAfterRecording: Bool

    /// Stable for one event occurrence. A recurring series shares its external ID.
    var id: String {
        "\(event.externalID ?? event.title)|\(event.start.timeIntervalSince1970)"
    }
}

/// Ranks calendar events for a recording, best match first, and says why the
/// first one is suggested. Pure logic over plain values, tested without EventKit.
///
/// Unlike `CalendarEventMatcher` (the automatic match), nothing is dropped:
/// the user decides. Weak candidates go lower instead.
enum CalendarSuggestions {
    /// Where to look for events.
    enum Scope: Equatable {
        /// The recording time, with `nearMargin` on each side.
        case near
        /// The recording time, with `wideMargin` on each side.
        case wide
        /// One whole day, for a session whose date is wrong (an import).
        case day(Date)

        var isDay: Bool {
            if case .day = self { return true }
            return false
        }
    }

    static let nearMargin: TimeInterval = 30 * 60
    static let wideMargin: TimeInterval = 4 * 60 * 60

    static func searchWindow(for recording: DateInterval, scope: Scope, calendar: Calendar = .current) -> DateInterval {
        switch scope {
        case .near:
            DateInterval(start: recording.start - nearMargin, end: recording.end + nearMargin)
        case .wide:
            DateInterval(start: recording.start - wideMargin, end: recording.end + wideMargin)
        case let .day(day):
            calendar.dateInterval(of: .day, for: day) ?? DateInterval(start: day, duration: 24 * 60 * 60)
        }
    }

    /// Every event, best first. For another day (`.day`), the recording time
    /// says nothing, so the list is in time order.
    static func rank(_ events: [CalendarEvent], recording: DateInterval, scope: Scope = .near) -> [CalendarSuggestion] {
        let suggestions = events.map { suggestion(for: $0, recording: recording) }
        if case .day = scope {
            return suggestions.sorted { lhs, rhs in
                lhs.event.isAllDay == rhs.event.isAllDay ? lhs.event.start < rhs.event.start : !lhs.event.isAllDay
            }
        }
        return suggestions.sorted(by: isBetter)
    }

    static func suggestion(for event: CalendarEvent, recording: DateInterval) -> CalendarSuggestion {
        let overlapStart = max(event.start, recording.start)
        let overlapEnd = min(event.end, recording.end)
        let overlap = max(0, overlapEnd.timeIntervalSince(overlapStart))
        let gap = overlap > 0
            ? 0
            : max(event.start.timeIntervalSince(recording.end), recording.start.timeIntervalSince(event.end), 0)
        let group: CalendarSuggestion.Group = if event.isAllDay {
            .allDay
        } else if event.selfStatus == .declined {
            .declined
        } else if overlap > 0 {
            .overlapping
        } else {
            .near
        }
        return CalendarSuggestion(
            event: event,
            group: group,
            overlap: overlap,
            overlapShare: recording.duration > 0 ? min(1, overlap / recording.duration) : 0,
            gap: gap,
            isAfterRecording: event.start >= recording.end,
        )
    }

    private static func isBetter(_ lhs: CalendarSuggestion, _ rhs: CalendarSuggestion) -> Bool {
        if lhs.group != rhs.group { return lhs.group < rhs.group }
        if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
        if lhs.gap != rhs.gap { return lhs.gap < rhs.gap }
        let order = tieBreak(lhs.event, rhs.event)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.event.start < rhs.event.start
    }

    /// The double-booking rules of `CalendarEventMatcher`: an accepted event,
    /// then the event with fewer guests (a 1:1 over a forum). A meeting with
    /// no guests at all is mostly a focus block, so it goes after one with guests.
    /// `.orderedAscending` when `lhs` goes first.
    private static func tieBreak(_ lhs: CalendarEvent, _ rhs: CalendarEvent) -> ComparisonResult {
        func first(_ lhsFirst: Bool) -> ComparisonResult { lhsFirst ? .orderedAscending : .orderedDescending }
        let lhsAccepted = lhs.selfStatus == .accepted
        if lhsAccepted != (rhs.selfStatus == .accepted) { return first(lhsAccepted) }
        if lhs.attendees.isEmpty != rhs.attendees.isEmpty { return first(!lhs.attendees.isEmpty) }
        if lhs.attendees.count != rhs.attendees.count { return first(lhs.attendees.count < rhs.attendees.count) }
        return .orderedSame
    }

    // MARK: - Why the first one

    /// Whether the list has a clear first choice, and why.
    struct Verdict: Equatable {
        let isSuggested: Bool
        let reason: String
    }

    static func verdict(for ranked: [CalendarSuggestion], scope: Scope = .near) -> Verdict? {
        guard let first = ranked.first else { return nil }
        if case .day = scope {
            return Verdict(
                isSuggested: false,
                reason: "Events on this day, in time order. Pick the meeting you recorded.",
            )
        }
        let second = ranked.dropFirst().first { $0.group == first.group }
        switch first.group {
        case .overlapping:
            return overlappingVerdict(first, second)
        case .near:
            return Verdict(isSuggested: true, reason: "No event overlaps the recording. This is the nearest: \(gapText(first)).")
        case .declined:
            return Verdict(isSuggested: false, reason: "The only events near the recording are events you declined.")
        case .allDay:
            return Verdict(isSuggested: false, reason: "Only all-day events are near the recording.")
        }
    }

    private static func overlappingVerdict(_ first: CalendarSuggestion, _ second: CalendarSuggestion?) -> Verdict {
        let overlapText = "It covers \(percent(first.overlapShare)) of the recording"
        guard let second, second.overlap == first.overlap else {
            return Verdict(isSuggested: true, reason: overlapText + ", more than any other event.")
        }
        if first.event.selfStatus == .accepted, second.event.selfStatus != .accepted {
            return Verdict(
                isSuggested: true,
                reason: overlapText + ". Another event has the same time; you accepted this one.",
            )
        }
        if tieBreak(first.event, second.event) == .orderedAscending {
            return Verdict(
                isSuggested: true,
                reason: overlapText + ". Another event has the same time; this one has fewer guests.",
            )
        }
        return Verdict(isSuggested: false, reason: "Two events have the same time. Pick the meeting you recorded.")
    }

    static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }

    static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes == 1 ? "1 min" : "\(minutes) min"
    }

    /// "starts 5 min after the recording", "ended 10 min before the recording".
    static func gapText(_ suggestion: CalendarSuggestion) -> String {
        guard suggestion.gap > 0 else { return "at the same time as the recording" }
        let gap = minutes(suggestion.gap)
        return suggestion.isAfterRecording ? "starts \(gap) after the recording" : "ended \(gap) before the recording"
    }
}
