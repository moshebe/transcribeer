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
/// combine: a session must fit every kind that has a value. Tags compare
/// without case and without spaces at the ends. A person is an id of `PeopleBook`.
struct HistoryFilter: Equatable {
    private(set) var tags: Set<String> = []
    private(set) var people: Set<String> = []
    private(set) var statuses: Set<SessionStatus> = []

    /// Number of picked values. The Filter button shows it.
    var count: Int { tags.count + people.count + statuses.count }
    var isActive: Bool { !(tags.isEmpty && people.isEmpty && statuses.isEmpty) }

    func hasTag(_ tag: String) -> Bool { tags.contains(Self.key(tag)) }
    func hasPerson(_ id: String) -> Bool { people.contains(id) }
    func hasStatus(_ status: SessionStatus) -> Bool { statuses.contains(status) }

    mutating func toggleTag(_ tag: String) { Self.toggle(Self.key(tag), in: &tags) }
    mutating func togglePerson(_ id: String) { Self.toggle(id, in: &people) }
    mutating func toggleStatus(_ status: SessionStatus) { Self.toggle(status, in: &statuses) }

    mutating func clear() { self = Self() }

    /// After a join in `book` the picked ids can stand for another person.
    mutating func follow(_ book: PeopleBook) {
        people = Set(people.map(book.id))
    }

    func matches(_ session: Session, book: PeopleBook) -> Bool {
        (tags.isEmpty || session.tags.contains { tags.contains(Self.key($0)) })
            && (people.isEmpty || session.people.contains { $0.key.map { people.contains(book.id($0)) } ?? false })
            && (statuses.isEmpty || statuses.contains(SessionStatus.of(session)))
    }

    /// Picked values as short text for VoiceOver and the help tag.
    func summary(tagNames: [String], people: [PeopleBook.Person]) -> String {
        let pickedTags = tagNames.filter(hasTag)
        let pickedPeople = people.filter { hasPerson($0.id) }.map(\.label)
        let pickedStatus = SessionStatus.allCases.filter(hasStatus).map(\.rawValue)
        return (pickedTags + pickedPeople + pickedStatus).joined(separator: ", ")
    }

    // MARK: - Options

    /// People to offer: `limit` of the most frequent, and the rest by name.
    /// Picked people are always among the first, so the user can turn them off.
    func peopleOptions(_ book: PeopleBook, limit: Int) -> (shown: [PeopleBook.Person], more: [PeopleBook.Person]) {
        let rest = book.people.dropFirst(limit)
        return (
            book.people.prefix(limit) + rest.filter { hasPerson($0.id) },
            rest.filter { !hasPerson($0.id) }
                .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending },
        )
    }

    private static func key(_ text: String) -> String { SessionTags.key(text) }

    private static func toggle<T: Hashable>(_ value: T, in set: inout Set<T>) {
        if set.remove(value) == nil { set.insert(value) }
    }
}
