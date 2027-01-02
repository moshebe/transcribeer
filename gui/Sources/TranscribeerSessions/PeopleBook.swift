import Foundation

/// Every person of all meetings, each once, with the best name we know.
///
/// One meeting often has only an email where another has the real name. The
/// book collects both, so every meeting shows the name.
///
/// The name of a person, best first: the user's choice, the name most
/// meetings give, a readable form of the email (`EmailName`).
///
/// Joined without a question: the same email, and a name with no email that is
/// equal to a full name of exactly one person with an email. Anything less
/// certain is a `Suggestion`: the user decides.
public struct PeopleBook: Equatable, Sendable {
    public struct Person: Equatable, Sendable, Identifiable {
        /// The `PersonRef.key` that stands for the person.
        public let id: String
        public let name: String
        /// The name comes from the email only.
        public let isGuess: Bool
        /// Every key of the person, `id` first.
        public let keys: [String]
        public let meetings: Int
        /// The name, with the email when another person has the same name.
        public fileprivate(set) var label: String

        public var emails: [String] { keys.filter { !$0.hasPrefix("name:") } }

        var words: [Substring] { PersonRef.fold(name).split(separator: " ") }
    }

    /// Two entries that may be one person.
    public struct Suggestion: Equatable, Sendable, Identifiable {
        public let source: Person
        public let target: Person
        public var id: String { source.id + "|" + target.id }
    }

    /// Most meetings first, then by name.
    public private(set) var people: [Person] = []
    public private(set) var suggestions: [Suggestion] = []
    private var indexByKey: [String: Int] = [:]
    private var spellings: [String: String] = [:]

    public init() {}

    public init(meetings: [[PersonRef]], choices: PeopleChoices = PeopleChoices()) {
        let facts = Facts(meetings: meetings)
        spellings = facts.spellings
        var groups = Self.explicitGroups(facts: facts, choices: choices)
        Self.joinEqualNames(&groups, facts: facts, choices: choices)
        people = groups.map { id, keys in
            let (name, isGuess) = Self.name(of: keys, facts: facts, choices: choices)
            return Person(
                id: id,
                name: name,
                isGuess: isGuess,
                keys: keys,
                meetings: Set(keys.flatMap { facts.meetings[$0] ?? [] }).count,
                label: name,
            )
        }
        .sorted { lhs, rhs in
            if lhs.meetings != rhs.meetings { return lhs.meetings > rhs.meetings }
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        labelEqualNames()
        for (index, person) in people.enumerated() {
            for key in person.keys { indexByKey[key] = index }
        }
        suggestions = Self.suggestions(people, choices: choices)
    }

    // MARK: - Lookup

    public func person(key: String) -> Person? {
        indexByKey[key].map { people[$0] }
    }

    public func person(_ ref: PersonRef) -> Person? {
        ref.key.flatMap(person(key:))
    }

    /// The id to filter by. Also for a key that the book does not know (yet).
    public func id(_ key: String) -> String {
        person(key: key)?.id ?? key
    }

    /// The name to show for `ref`, and whether it comes from the email only.
    /// `nil` when there is only an email that is not readable as a name.
    public func name(of ref: PersonRef) -> (text: String, isGuess: Bool)? {
        if let person = person(ref), !person.isGuess, !person.name.contains("@") { return (person.name, false) }
        if let name = ref.name { return (name, false) }
        return ref.email.flatMap(EmailName.readable).map { ($0, true) }
    }

    /// Whether every person of `old` still has the same id and name here.
    public func keepsNames(of old: Self) -> Bool {
        old.people.allSatisfy { person in
            person.keys.allSatisfy { key in
                let now = self.person(key: key)
                return now?.id == person.id && now?.name == person.name
            }
        }
    }

    /// The name of one entry of a person, as the meetings wrote it.
    public func spelling(ofKey key: String) -> String {
        spellings[key] ?? key
    }

    // MARK: - Build

    /// What the meetings say, by `PersonRef.key`.
    private struct Facts {
        var meetings: [String: Set<Int>] = [:]
        /// How often each name was given to an email.
        var names: [String: [String: Int]] = [:]
        var spellings: [String: String] = [:]

        init(meetings list: [[PersonRef]]) {
            for (index, refs) in list.enumerated() {
                for ref in refs {
                    guard let key = ref.key else { continue }
                    meetings[key, default: []].insert(index)
                    if let name = ref.name { names[key, default: [:]][name, default: 0] += 1 }
                    if spellings[key] == nil { spellings[key] = ref.email ?? ref.name }
                }
            }
        }

        func realName(_ key: String) -> String? {
            names[key]?.max { lhs, rhs in
                lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
            }?.key
        }
    }

    /// Entries joined by the user, by the id of the group.
    private static func explicitGroups(facts: Facts, choices: PeopleChoices) -> [String: [String]] {
        var groups: [String: [String]] = [:]
        for key in facts.meetings.keys.sorted() {
            var root = key
            var visited: Set<String> = [key]
            while let next = choices.same[root], facts.meetings[next] != nil, visited.insert(next).inserted {
                root = next
            }
            // A damaged file can hold a loop: the first key stands for all of it.
            if choices.same[root].map(visited.contains) == true { root = visited.min() ?? root }
            groups[root, default: []].append(key)
        }
        for (root, keys) in groups { groups[root] = [root] + keys.filter { $0 != root } }
        return groups
    }

    /// A name with no email joins the one person with an email and that full name.
    private static func joinEqualNames(_ groups: inout [String: [String]], facts: Facts, choices: PeopleChoices) {
        var withEmail: [String: [String]] = [:]
        var nameOnly: [(id: String, name: String)] = []
        for (id, keys) in groups {
            let name = PersonRef.fold(name(of: keys, facts: facts, choices: choices).name)
            if keys.contains(where: { !$0.hasPrefix("name:") }) {
                // Every name the meetings give this person, not only the one shown.
                let known = keys.flatMap { facts.names[$0]?.keys.map(PersonRef.fold) ?? [] }
                for name in Set(known + [name]) { withEmail[name, default: []].append(id) }
            } else {
                nameOnly.append((id, name))
            }
        }
        for (id, name) in nameOnly.sorted(by: { $0.id < $1.id }) {
            guard name.contains(" "), let targets = withEmail[name], targets.count == 1, let target = targets.first,
                  let keys = groups[id], let targetKeys = groups[target],
                  !choices.areDifferent(keys, targetKeys)
            else { continue }
            groups[target] = targetKeys + keys
            groups.removeValue(forKey: id)
        }
    }

    private static func name(
        of keys: [String],
        facts: Facts,
        choices: PeopleChoices,
    ) -> (name: String, isGuess: Bool) {
        for find in [{ choices.names[$0] }, facts.realName] as [(String) -> String?] {
            if let name = keys.lazy.compactMap(find).first { return (name, false) }
        }
        let email = keys.first ?? ""
        return (keys.lazy.compactMap(EmailName.readable).first ?? facts.spellings[email] ?? email, true)
    }

    /// People with equal names get the email domain, or the full email when
    /// the domains are equal too.
    private mutating func labelEqualNames() {
        let groups = Dictionary(grouping: people.indices) { PersonRef.fold(people[$0].name) }
        for indices in groups.values where indices.count > 1 {
            let domains = indices.compactMap { people[$0].emails.first.map(Self.domain) }
            let isDistinct = Set(domains).count == domains.count
            for index in indices {
                guard let email = people[index].emails.first else { continue }
                people[index].label += " (\(isDistinct ? Self.domain(email) : email))"
            }
        }
    }

    private static func domain(_ email: String) -> String {
        email.split(separator: "@").last.map(String.init) ?? email
    }

    // MARK: - Suggestions

    private static func suggestions(_ people: [Person], choices: PeopleChoices) -> [Suggestion] {
        var result: [Suggestion] = []
        func add(_ source: Person, _ target: Person) {
            guard !choices.areDifferent(source.keys, target.keys) else { return }
            result.append(Suggestion(source: source, target: target))
        }
        // The same full name on two addresses. `people` has the most frequent first.
        var firstByName: [String: Person] = [:]
        for person in people where person.words.count > 1 {
            let name = PersonRef.fold(person.name)
            if let first = firstByName[name] { add(person, first) } else { firstByName[name] = person }
        }
        // "Gil" and the only person whose first name is Gil.
        let byFirstName = Dictionary(grouping: people.filter { $0.words.count > 1 }) { $0.words.first ?? "" }
        for person in people where person.words.count == 1 {
            guard let candidates = byFirstName[person.words[0]], candidates.count == 1, let match = candidates.first,
                  // Two mailboxes of one company are mostly two people.
                  Set(person.emails.map(domain)).isDisjoint(with: match.emails.map(domain))
            else { continue }
            add(person, match)
        }
        return result
    }
}
