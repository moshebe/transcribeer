import Foundation

/// The tags of one session, as `meta.json` stores them:
///
/// ```json
/// "tags": ["1:1", "hiring"],
/// "tag_sources": { "1:1": "rule", "hiring": "user" },
/// "removed_tags": ["Team sync"]
/// ```
///
/// - `tags` is an array of strings. Python-era sessions have only this key.
/// - A tag with no entry in `tag_sources` is the user's.
/// - A tag the user removes goes to `removed_tags`; a rule never adds it again.
/// - Tags compare without case and without spaces at the ends (`key(_:)`).
public struct SessionTags: Equatable, Sendable {
    public enum Source: String, Sendable {
        case user
        case rule
    }

    public static let tagsKey = "tags"
    public static let sourcesKey = "tag_sources"
    public static let removedKey = "removed_tags"

    /// Tags every user has. Rules apply them (`TagRules`).
    public static let builtIn = ["1:1", "Interview", "Directors", "Customer", "Team sync"]

    /// Longest tag, in characters. Longer text is cut.
    public static let maxLength = 40

    /// Tags in the order they were added, as the user wrote them.
    public private(set) var tags: [String]
    private var ruleKeys: Set<String>
    /// Removed tags, as written.
    public private(set) var removed: [String]

    public init() {
        tags = []
        ruleKeys = []
        removed = []
    }

    /// Read the three keys from `meta.json`. Bad values read as empty, so a
    /// hand-edited file never hides the session.
    public init(meta: [String: Any]) {
        self.init()
        for tag in Self.strings(meta[Self.tagsKey]) where !contains(tag) {
            tags.append(tag)
        }
        let sources = meta[Self.sourcesKey] as? [String: Any] ?? [:]
        let ruleTags = sources.compactMap { tag, source in
            (source as? String) == Source.rule.rawValue ? Self.key(tag) : nil
        }
        ruleKeys = Set(ruleTags).intersection(tags.map(Self.key))
        for tag in Self.strings(meta[Self.removedKey]) where !removed.contains(where: { Self.same($0, tag) }) {
            removed.append(tag)
        }
    }

    // MARK: - Comparing

    /// The compare form of a tag: no spaces at the ends, no case.
    public static func key(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func same(_ lhs: String, _ rhs: String) -> Bool {
        key(lhs) == key(rhs)
    }

    /// `text` as a tag: trimmed, inner runs of white space made one space,
    /// at most `maxLength` characters. `nil` when nothing is left.
    public static func clean(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(maxLength))
    }

    public var isEmpty: Bool { tags.isEmpty }

    public func contains(_ tag: String) -> Bool {
        tags.contains { Self.same($0, tag) }
    }

    public func isRemoved(_ tag: String) -> Bool {
        removed.contains { Self.same($0, tag) }
    }

    public func source(of tag: String) -> Source {
        ruleKeys.contains(Self.key(tag)) ? .rule : .user
    }

    // MARK: - Changing

    /// The user adds `tag`. It leaves `removed_tags`, and a rule tag with
    /// the same key becomes the user's, so a rule never takes it away.
    public mutating func add(_ tag: String) {
        guard let tag = Self.clean(tag) else { return }
        removed.removeAll { Self.same($0, tag) }
        ruleKeys.remove(Self.key(tag))
        if !contains(tag) { tags.append(tag) }
    }

    /// The user removes `tag`. It goes to `removed_tags`.
    public mutating func remove(_ tag: String) {
        guard let tag = Self.clean(tag) else { return }
        let existing = tags.first { Self.same($0, tag) } ?? tag
        tags.removeAll { Self.same($0, tag) }
        ruleKeys.remove(Self.key(tag))
        if !isRemoved(tag) { removed.append(existing) }
    }

    /// Set the tags rules give now. Rule tags the rules no longer give go
    /// away; new ones are added unless the user removed them. The user's
    /// tags stay as they are.
    public mutating func applyRules(_ ruleTags: [String]) {
        let wanted = ruleTags.compactMap(Self.clean)
        let wantedKeys = Set(wanted.map(Self.key))
        tags.removeAll { ruleKeys.contains(Self.key($0)) && !wantedKeys.contains(Self.key($0)) }
        ruleKeys.formIntersection(wantedKeys)
        for tag in wanted where !contains(tag) && !isRemoved(tag) {
            tags.append(tag)
            ruleKeys.insert(Self.key(tag))
        }
    }

    // MARK: - Writing

    /// Write the three keys into `meta`. Empty keys are left out, so a
    /// session with no tags keeps the shape older versions wrote.
    public func write(into meta: inout [String: Any]) {
        if tags.isEmpty {
            meta.removeValue(forKey: Self.tagsKey)
            meta.removeValue(forKey: Self.sourcesKey)
        } else {
            meta[Self.tagsKey] = tags
            meta[Self.sourcesKey] = Dictionary(
                tags.map { ($0, source(of: $0).rawValue) },
                uniquingKeysWith: { first, _ in first },
            )
        }
        if removed.isEmpty {
            meta.removeValue(forKey: Self.removedKey)
        } else {
            meta[Self.removedKey] = removed
        }
    }

    private static func strings(_ raw: Any?) -> [String] {
        (raw as? [Any] ?? []).compactMap { ($0 as? String).flatMap(clean) }
    }
}
