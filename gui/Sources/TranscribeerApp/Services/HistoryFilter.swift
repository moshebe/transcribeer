import Foundation
import TranscribeerSessions

/// Where a session is in the pipeline, for the History filter. The three
/// values never overlap.
enum SessionStatus: String, CaseIterable, Identifiable {
    case complete = "Complete"
    case notComplete = "Not complete"
    case failed = "Failed"

    var id: String { rawValue }

    static func of(_ session: Session) -> Self {
        if session.lastFailure != nil { return .failed }
        return session.hasSummary ? .complete : .notComplete
    }
}

/// The History sidebar filter: tags, people and status.
///
/// Several values of one kind list a session that has any of them. Kinds
/// combine: a session must fit every kind that has a value. Names compare
/// without case and without spaces at the ends.
struct HistoryFilter: Equatable {
    private(set) var tags: Set<String> = []
    private(set) var people: Set<String> = []
    private(set) var statuses: Set<SessionStatus> = []

    /// Number of picked values. The Filter button shows it.
    var count: Int { tags.count + people.count + statuses.count }
    var isActive: Bool { !(tags.isEmpty && people.isEmpty && statuses.isEmpty) }

    func hasTag(_ tag: String) -> Bool { tags.contains(Self.key(tag)) }
    func hasPerson(_ name: String) -> Bool { people.contains(Self.key(name)) }
    func hasStatus(_ status: SessionStatus) -> Bool { statuses.contains(status) }

    mutating func toggleTag(_ tag: String) { Self.toggle(Self.key(tag), in: &tags) }
    mutating func togglePerson(_ name: String) { Self.toggle(Self.key(name), in: &people) }
    mutating func toggleStatus(_ status: SessionStatus) { Self.toggle(status, in: &statuses) }

    mutating func clear() { self = Self() }

    func matches(_ session: Session) -> Bool {
        (tags.isEmpty || session.tags.contains { tags.contains(Self.key($0)) })
            && (people.isEmpty || session.people.contains { people.contains(Self.key($0)) })
            && (statuses.isEmpty || statuses.contains(SessionStatus.of(session)))
    }

    /// Picked values as short text for VoiceOver and the help tag.
    func summary(tagNames: [String], peopleNames: [String]) -> String {
        let pickedTags = tagNames.filter(hasTag)
        let pickedPeople = peopleNames.filter(hasPerson)
        let pickedStatus = SessionStatus.allCases.filter(hasStatus).map(\.rawValue)
        return (pickedTags + pickedPeople + pickedStatus).joined(separator: ", ")
    }

    // MARK: - Options

    /// People to offer: the most frequent first, then by name. Picked names
    /// always stay in the list, so the user can turn them off.
    func peopleOptions(_ sessions: [Session], limit: Int) -> [String] {
        var counts: [String: Int] = [:]
        var spelling: [String: String] = [:]
        for name in sessions.flatMap(\.people) {
            let key = Self.key(name)
            counts[key, default: 0] += 1
            if spelling[key] == nil { spelling[key] = name }
        }
        let ranked = counts.keys.sorted { lhs, rhs in
            counts[lhs] == counts[rhs]
                ? (spelling[lhs] ?? lhs).localizedCaseInsensitiveCompare(spelling[rhs] ?? rhs) == .orderedAscending
                : counts[lhs, default: 0] > counts[rhs, default: 0]
        }
        let shown = ranked.prefix(limit) + ranked.dropFirst(limit).filter(people.contains)
        return shown.compactMap { spelling[$0] }
    }

    private static func key(_ text: String) -> String { SessionTags.key(text) }

    private static func toggle<T: Hashable>(_ value: T, in set: inout Set<T>) {
        if set.remove(value) == nil { set.insert(value) }
    }
}
