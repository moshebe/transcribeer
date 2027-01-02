import Foundation

/// What the user decided about people: `people.json` in the sessions folder.
/// Every key is a `PersonRef.key` (an email, or `name:<name>`).
public struct PeopleChoices: Equatable, Sendable, Codable {
    public static let fileName = "people.json"

    public var version = 1
    /// The user's name for a person.
    public var names: [String: String] = [:]
    /// A person to the person they are the same as.
    public var same: [String: String] = [:]
    /// Pairs the user said are different people: no suggestion and no join.
    public var different: [[String]] = []

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        names = try values.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        same = try values.decodeIfPresent([String: String].self, forKey: .same) ?? [:]
        different = try values.decodeIfPresent([[String]].self, forKey: .different) ?? []
    }

    public var isEmpty: Bool { names.isEmpty && same.isEmpty && different.isEmpty }

    /// The choices stored in the sessions folder `root`. None when the file
    /// is missing or damaged.
    public static func load(root: URL) -> Self {
        let url = root.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    // MARK: - Edits

    public mutating func rename(_ id: String, to name: String) {
        names[id] = name
    }

    /// `source` is the same person as `target`, and keeps the name of `target`.
    public mutating func join(_ source: PeopleBook.Person, into target: PeopleBook.Person) {
        guard source.id != target.id else { return }
        let keys = Set(source.keys)
        let targetKeys = Set(target.keys)
        different.removeAll { pair in
            !keys.isDisjoint(with: pair) && !targetKeys.isDisjoint(with: pair)
        }
        same.removeValue(forKey: target.id)
        for key in source.keys where key != target.id { same[key] = target.id }
        // Without this, a name from `source` could win over the one the user picked.
        if target.isGuess || source.keys.contains(where: { names[$0] != nil }) { names[target.id] = target.name }
    }

    public mutating func markDifferent(_ one: String, _ other: String) {
        let pair = [one, other].sorted()
        if !different.contains(pair) { different.append(pair) }
    }

    /// Take `key` out of `person` again.
    public mutating func separate(_ key: String, from person: PeopleBook.Person) {
        same.removeValue(forKey: key)
        for other in person.keys where other != key { markDifferent(key, other) }
    }

    func areDifferent(_ one: [String], _ other: [String]) -> Bool {
        guard !different.isEmpty else { return false }
        let first = Set(one)
        let second = Set(other)
        return different.contains { pair in
            guard pair.count == 2 else { return false }
            return (first.contains(pair[0]) && second.contains(pair[1]))
                || (first.contains(pair[1]) && second.contains(pair[0]))
        }
    }
}
