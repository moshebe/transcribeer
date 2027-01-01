import Foundation
import TranscribeerSessions

/// What happens to the session name when the user picks an event.
enum CalendarNameRule {
    enum Decision: Equatable {
        /// The session has no name, or an automatic one: use the event title.
        case apply
        /// The user wrote the name: ask before the title replaces it.
        case offer
        /// Nothing to change.
        case keep
    }

    static func decide(current: String, source: SessionNameSource?, title: String) -> Decision {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, current != title else { return .keep }
        return SessionManager.shouldReplaceName(current: current, currentSource: source, with: .calendar)
            ? .apply : .offer
    }
}

/// The user's own calendar choices in `meta.json`: the picked event, a removed
/// match, the "Use in summary" switch and edits to the invited people.
extension SessionManager {
    static let calendarRemovedKey = "calendar_match_removed"
    static let calendarInSummaryKey = "calendar_in_summary"

    /// The keys a calendar choice changes, for undo. The user's edits of the
    /// people are not in it: they are stored apart from the event, and an
    /// undo of the match keeps them.
    static let calendarChoiceKeys = [calendarEventKey, calendarRemovedKey, calendarInSummaryKey] + calendarNameKeys
    private static let calendarNameKeys = ["name", "name_source", "replaced_name", "replaced_name_source"]

    /// The user picked or removed the event: an automatic match must not
    /// change it.
    static func isCalendarChosenByUser(_ meta: [String: Any]) -> Bool {
        let stage = (meta[calendarEventKey] as? [String: Any])?["matched_at"] as? String
        return stage == CalendarMatchStage.user.rawValue || meta[calendarRemovedKey] as? Bool == true
    }

    static func calendarMatchStage(_ meta: [String: Any]) -> CalendarMatchStage? {
        ((meta[calendarEventKey] as? [String: Any])?["matched_at"] as? String).flatMap(CalendarMatchStage.init)
    }

    /// Whether the next summary gets the event. On by default for an event
    /// the user picked, off for an automatic match (the user never saw it).
    static func calendarInSummary(_ meta: [String: Any]) -> Bool {
        guard meta[calendarEventKey] != nil else { return false }
        if let stored = meta[calendarInSummaryKey] as? Bool { return stored }
        return calendarMatchStage(meta) == .user
    }

    /// Save the event the user picked. Returns what to do with the name.
    @discardableResult
    static func chooseCalendarEvent(_ dir: URL, _ event: CalendarEvent) -> CalendarNameRule.Decision {
        var meta = readMeta(dir)
        meta[calendarEventKey] = event.dict(matchedAt: .user, using: isoFormatter)
        meta.removeValue(forKey: calendarRemovedKey)
        meta[calendarInSummaryKey] = true
        let current = meta["name"] as? String ?? ""
        let source = (meta["name_source"] as? String).flatMap(SessionNameSource.init(rawValue:))
        let decision = CalendarNameRule.decide(current: current, source: source, title: event.title)
        writeMeta(dir, meta)
        if decision == .apply { setAutomaticName(dir, event.title, source: .calendar) }
        return decision
    }

    /// The user accepted the event title in place of their own name. Removing
    /// the match later gives their name back.
    static func useEventTitleAsName(_ dir: URL) {
        var meta = readMeta(dir)
        let event = meta[calendarEventKey] as? [String: Any]
        guard let title = event?["title"] as? String, !title.isEmpty else { return }
        let current = meta["name"] as? String ?? ""
        if !current.isEmpty, meta["name_source"] as? String != SessionNameSource.calendar.rawValue {
            meta["replaced_name"] = current
            meta["replaced_name_source"] = meta["name_source"] as? String ?? SessionNameSource.user.rawValue
        }
        meta["name"] = title
        meta["name_source"] = SessionNameSource.calendar.rawValue
        writeMeta(dir, meta)
    }

    /// Remove the match, and remember that the user did, so a later automatic
    /// match does not add it back. The people the user added stay.
    static func removeCalendarMatchByUser(_ dir: URL) {
        clearCalendarMatch(dir)
        var meta = readMeta(dir)
        meta[calendarRemovedKey] = true
        meta.removeValue(forKey: calendarInSummaryKey)
        writeMeta(dir, meta)
    }

    static func setCalendarInSummary(_ dir: URL, _ enabled: Bool) {
        var meta = readMeta(dir)
        meta[calendarInSummaryKey] = enabled
        writeMeta(dir, meta)
    }

    static func setPeopleEdits(_ dir: URL, _ edits: SessionPeople.Edits) {
        var meta = readMeta(dir)
        if edits.isEmpty {
            meta.removeValue(forKey: SessionPeople.editsKey)
        } else {
            meta[SessionPeople.editsKey] = edits.dict
        }
        writeMeta(dir, meta)
    }

    // MARK: - Undo

    /// The calendar part of `meta.json`, to put back with `restoreCalendarChoice`.
    struct CalendarChoiceSnapshot {
        fileprivate let values: [String: Any]
    }

    static func calendarChoiceSnapshot(_ dir: URL) -> CalendarChoiceSnapshot {
        let meta = readMeta(dir)
        return CalendarChoiceSnapshot(values: meta.filter { calendarChoiceKeys.contains($0.key) })
    }

    /// Puts `snapshot` back. `nameAfter` is the session name right after the
    /// choice: a title that the user typed later stays.
    static func restoreCalendarChoice(_ dir: URL, _ snapshot: CalendarChoiceSnapshot, nameAfter: String?) {
        var meta = readMeta(dir)
        let isOwnName = meta["name_source"] as? String == SessionNameSource.calendar.rawValue
            || meta["name"] as? String == nameAfter
        let keys = isOwnName ? calendarChoiceKeys : calendarChoiceKeys.filter { !calendarNameKeys.contains($0) }
        for key in keys { meta[key] = snapshot.values[key] }
        writeMeta(dir, meta)
    }
}
