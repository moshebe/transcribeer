import Foundation

/// `index.jsonl` in the sessions folder: one JSON object on each line, one
/// line for each session, newest first.
///
/// The index is never a source of truth. The app rebuilds it from the
/// session folders, and `transcribeer-mcp` reads the folders, not the index.
/// Agents search it with grep or jq instead of reading every session.
///
/// Fields of a line, in this order (unknown values are left out):
/// `v`, `id`, `start`, `duration_seconds`, `title`, `tags`, `people`,
/// `language`, `description`, `topics`, `keywords`, `action_items`,
/// `action_items_open`, `has_transcript`, `has_summary`, `outline`. `topics`
/// (titles), `keywords`, `action_items` (a count) and `action_items_open`
/// (the count the user has not checked off) come from `outline.json` and are
/// left out without one; `outline` is `fresh`, `stale` or `missing`.
public enum SessionIndex {
    public static let fileName = "index.jsonl"
    /// `v` of every line. A reader ignores a line with a higher value.
    public static let version = 1

    /// One line of the index, with the key it sorts by.
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let start: Date
        /// The JSON object, with no line break.
        public let line: String

        public init(record: SessionRecord, durationSeconds: Double?, outline: SessionOutline.Loaded? = nil) {
            id = record.id
            start = record.start
            line = SessionIndex.line(for: record, durationSeconds: durationSeconds, outline: outline)
        }

        /// Newest first, then id descending, as `SessionStore.list()` sorts.
        public static func newestFirst(_ lhs: Self, _ rhs: Self) -> Bool {
            lhs.start == rhs.start ? lhs.id > rhs.id : lhs.start > rhs.start
        }
    }

    /// The whole file for `entries`: newest first, each line ending with a
    /// line break. Empty for no sessions.
    public static func file(_ entries: some Sequence<Entry>) -> Data {
        let lines = entries.sorted(by: Entry.newestFirst).map { $0.line + "\n" }
        return Data(lines.joined().utf8)
    }

    /// Whether `data` looks like a file the app wrote: empty, or a first line
    /// that starts with the version key.
    public static func isOwnFile(_ data: Data) -> Bool {
        data.isEmpty || data.starts(with: Data("{\"v\":".utf8))
    }

    /// The JSON line for one session.
    public static func line(
        for record: SessionRecord,
        durationSeconds: Double?,
        outline loaded: SessionOutline.Loaded? = nil,
    ) -> String {
        var fields: [(String, Any)] = [
            ("v", version),
            ("id", record.id),
            ("start", SessionFiles.isoFormatter.string(from: record.start)),
        ]
        if let seconds = SessionFiles.validSeconds(durationSeconds) {
            fields.append(("duration_seconds", Int(seconds.rounded())))
        }
        fields.append(("title", record.title))
        fields.append(("tags", record.tags.tags))
        fields.append(("people", record.meetingPeople.map(\.jsonObject)))
        if let language = record.language, !language.isEmpty {
            fields.append(("language", language))
        }
        if let description = record.description {
            fields.append(("description", description))
        }
        if let outline = loaded?.outline {
            fields.append(("topics", outline.topics.map(\.title)))
            fields.append(("keywords", outline.keywords))
            fields.append(("action_items", outline.actionItems.count))
            fields.append(("action_items_open", outline.actionItems.count - outline.doneCount))
        }
        fields.append(("has_transcript", record.hasTranscript))
        fields.append(("has_summary", record.hasSummary))
        fields.append(("outline", (loaded?.status ?? .missing).rawValue))
        return "{" + fields.map { key, value in "\(json(key)):\(json(value))" }.joined(separator: ",") + "}"
    }

    /// One JSON value on one line. JSON escapes line breaks inside strings,
    /// so a title with a line break can't split a line of the index.
    private static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: value,
            options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes],
        ) else { return "null" }
        return String(bytes: data, encoding: .utf8) ?? "null"
    }
}

public extension SessionStore {
    /// The session id of `folder` when it is directly inside `root`, else
    /// `nil`. The folder itself need not exist any more (a deleted session).
    func id(ofFolder folder: URL) -> String? {
        let id = folder.standardizedFileURL.lastPathComponent
        guard Self.isValidID(id),
              let parent = Self.canonical(folder.deletingLastPathComponent()),
              parent.path == root.path
        else { return nil }
        return id
    }
}
