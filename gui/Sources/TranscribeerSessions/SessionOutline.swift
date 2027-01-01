import CryptoKit
import Foundation

/// `outline.json` in a session folder: the topics of a meeting with their
/// times, the decisions, the action items, keywords and tag suggestions.
///
/// An AI call makes it after the summary. The app checks the reply before it
/// writes the file (`SessionOutline.Check`), and every reader parses the file
/// with the same rules, so a file changed by hand can't break a reader.
///
/// ```json
/// {
///   "version": 1,
///   "created_at": "2026-11-02T10:31:14.000Z",
///   "backend": "openai",
///   "model": "gpt-4o-mini",
///   "transcript_sha256": "6466…",
///   "topics": [{ "title": "Budget", "start_seconds": 15, "end_seconds": 72, "summary": "It is ready." }],
///   "decisions": [{ "text": "Ship on Friday", "start_seconds": 40 }],
///   "action_items": [{ "text": "Send the budget", "owner": "Alex", "due": "Friday", "start_seconds": 60 }],
///   "keywords": ["budget"],
///   "suggested_tags": ["Customer"]
/// }
/// ```
///
/// The user can edit the outline. An edited file keeps `version` 1, so an
/// older reader still reads it, and adds optional fields:
///
/// - `edited_at`: when the user last changed it. An edited outline is the
///   user's: no automatic run replaces it (`SessionManager.saveOutline`).
/// - `done: true` on an action item that is done.
/// - `untimed: true` on an item the user added. It has no time in the
///   recording; `start_seconds` is 0 so an older reader keeps the item.
public struct SessionOutline: Equatable, Sendable {
    public static let fileName = "outline.json"
    /// `version` of the files this build writes. A reader ignores a file
    /// with a higher version.
    public static let version = 1

    public struct Topic: Equatable, Sendable {
        public var title: String
        /// `nil` for a topic the user added: it has no time.
        public let startSeconds: Int?
        public let endSeconds: Int?
        public let summary: String?

        public init(title: String, startSeconds: Int?, endSeconds: Int? = nil, summary: String? = nil) {
            self.title = title
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.summary = summary
        }
    }

    public struct Decision: Equatable, Sendable {
        public var text: String
        /// `nil` for a decision the user added.
        public let startSeconds: Int?

        public init(text: String, startSeconds: Int?) {
            self.text = text
            self.startSeconds = startSeconds
        }
    }

    public struct ActionItem: Equatable, Sendable {
        public var text: String
        /// Only when the transcript names the owner, or the user typed one.
        public var owner: String?
        /// The spoken text ("before Friday"), never a computed date.
        public var due: String?
        /// `nil` for an action item the user added.
        public var startSeconds: Int?
        /// The user checked it off. Never set by the AI.
        public var done: Bool

        public init(text: String, owner: String? = nil, due: String? = nil, startSeconds: Int?, done: Bool = false) {
            self.text = text
            self.owner = owner
            self.due = due
            self.startSeconds = startSeconds
            self.done = done
        }
    }

    /// The parts of the outline before and after `seconds`, for a split
    /// meeting. The times of the second part start at 0. The keywords and the
    /// suggested tags have no time, so nobody can tell which half they are
    /// from: both halves go without them. Items the user added with no time
    /// stay in the first part, which keeps the folder. A done item stays
    /// done, and `edited_at` goes to both parts.
    ///
    /// `nil` for a half with no topic, decision or action item.
    public func partition(at seconds: Double, leftSHA256: String, rightSHA256: String) -> (left: Self?, right: Self?) {
        let cut = Int(seconds.rounded())
        func isLeft(_ start: Int?) -> Bool { start.map { $0 < cut } ?? true }
        func shifted(_ start: Int?) -> Int? { start.map { $0 - cut } }
        var left = self
        left.transcriptSHA256 = leftSHA256
        left.keywords = []
        left.suggestedTags = []
        var right = left
        right.transcriptSHA256 = rightSHA256

        left.topics = topics.filter { isLeft($0.startSeconds) }.map { topic in
            Topic(
                title: topic.title,
                startSeconds: topic.startSeconds,
                endSeconds: topic.endSeconds.map { min($0, cut) },
                summary: topic.summary,
            )
        }
        left.decisions = decisions.filter { isLeft($0.startSeconds) }
        left.actionItems = actionItems.filter { isLeft($0.startSeconds) }
        right.topics = topics.filter { !isLeft($0.startSeconds) }.map { topic in
            Topic(
                title: topic.title,
                startSeconds: shifted(topic.startSeconds),
                endSeconds: topic.endSeconds.map { $0 - cut },
                summary: topic.summary,
            )
        }
        right.decisions = decisions.filter { !isLeft($0.startSeconds) }
            .map { Decision(text: $0.text, startSeconds: shifted($0.startSeconds)) }
        right.actionItems = actionItems.filter { !isLeft($0.startSeconds) }.map { item in
            var moved = item
            moved.startSeconds = shifted(item.startSeconds)
            return moved
        }
        return (left.isEmpty ? nil : left, right.isEmpty ? nil : right)
    }

    /// No topic, no decision and no action item.
    public var isEmpty: Bool {
        topics.isEmpty && decisions.isEmpty && actionItems.isEmpty
    }

    /// The user changed this outline (`edited_at`).
    public var isEdited: Bool { editedAt != nil }

    /// Whether an outline still matches its transcript.
    public enum Status: String, Sendable {
        case fresh
        /// The transcript changed after the outline was made.
        case stale
        case missing
    }

    public var createdAt: Date
    public var backend: String
    public var model: String
    /// SHA-256 (hex) of `transcript.txt` when the outline was made.
    public var transcriptSHA256: String
    public var topics: [Topic]
    public var decisions: [Decision]
    public var actionItems: [ActionItem]
    public var keywords: [String]
    public var suggestedTags: [String]
    /// When the user last changed the outline; `nil` for the AI's outline.
    public var editedAt: Date?

    public init(
        createdAt: Date,
        backend: String,
        model: String,
        transcriptSHA256: String,
        topics: [Topic] = [],
        decisions: [Decision] = [],
        actionItems: [ActionItem] = [],
        keywords: [String] = [],
        suggestedTags: [String] = [],
        editedAt: Date? = nil,
    ) {
        self.createdAt = createdAt
        self.backend = backend
        self.model = model
        self.transcriptSHA256 = transcriptSHA256
        self.topics = topics
        self.decisions = decisions
        self.actionItems = actionItems
        self.keywords = keywords
        self.suggestedTags = suggestedTags
        self.editedAt = editedAt
    }

    // MARK: - Limits

    public enum Limits {
        public static let topics = 20
        public static let decisions = 20
        public static let actionItems = 30
        public static let keywords = 15
        public static let suggestedTags = 5
        public static let titleLength = 120
        public static let textLength = 300
        public static let nameLength = 80
        public static let dueLength = 60
        public static let keywordLength = 60
    }

    // MARK: - Hash

    /// Lowercase hex SHA-256 of `data`, as `transcript_sha256` stores it.
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(_ text: String) -> String {
        sha256(Data(text.utf8))
    }

    /// `fresh` when `transcript` (the bytes of `transcript.txt`) has the
    /// hash the outline was made from. With no transcript (the clean-up of
    /// old transcripts removed it), the outline stays `fresh`: nothing
    /// newer can differ from it.
    public func status(transcript: Data?) -> Status {
        guard let transcript else { return .fresh }
        return Self.sha256(transcript) == transcriptSHA256 ? .fresh : .stale
    }

    // MARK: - Reading

    /// Parse `outline.json`. `nil` when it is not a JSON object, has no
    /// version, or has a version this build doesn't know. Entries that break
    /// a rule are dropped; times are not checked against a transcript here.
    public init?(data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? Int, version >= 1, version <= Self.version
        else { return nil }
        let check = Check(maxSeconds: nil, readsUserFields: true)
        self.init(
            createdAt: SessionFiles.parseDate(json["created_at"]) ?? .distantPast,
            backend: Check.text(json["backend"], max: Limits.nameLength) ?? "",
            model: Check.text(json["model"], max: Limits.nameLength) ?? "",
            transcriptSHA256: (json["transcript_sha256"] as? String) ?? "",
            editedAt: SessionFiles.parseDate(json["edited_at"]),
        )
        check.fill(&self, from: json)
    }

    // MARK: - Writing

    /// The file content: known fields only, keys sorted, pretty printed.
    public func jsonData() throws -> Data {
        try JSONSerialization.data(withJSONObject: jsonObject, options: [.prettyPrinted, .sortedKeys])
    }

    public var jsonObject: [String: Any] {
        var object: [String: Any] = [
            "version": Self.version,
            "created_at": SessionFiles.isoFormatter.string(from: createdAt),
            "backend": backend,
            "model": model,
            "transcript_sha256": transcriptSHA256,
            "topics": topics.map(\.jsonObject),
            "decisions": decisions.map(\.jsonObject),
            "action_items": actionItems.map(\.jsonObject),
            "keywords": keywords,
            "suggested_tags": suggestedTags,
        ]
        object["edited_at"] = editedAt.map(SessionFiles.isoFormatter.string(from:))
        return object
    }

    /// `start_seconds` and `untimed` of an item: an item with no time writes
    /// 0, so a reader from before `untimed` still keeps it.
    static func timeFields(_ seconds: Int?, into item: inout [String: Any]) {
        item["start_seconds"] = seconds ?? 0
        if seconds == nil { item["untimed"] = true }
    }
}

public extension SessionOutline.Topic {
    var jsonObject: [String: Any] {
        var item: [String: Any] = ["title": title]
        SessionOutline.timeFields(startSeconds, into: &item)
        item["end_seconds"] = endSeconds
        item["summary"] = summary
        return item
    }
}

public extension SessionOutline.Decision {
    var jsonObject: [String: Any] {
        var item: [String: Any] = ["text": text]
        SessionOutline.timeFields(startSeconds, into: &item)
        return item
    }
}

public extension SessionOutline.ActionItem {
    var jsonObject: [String: Any] {
        var item: [String: Any] = ["text": text]
        SessionOutline.timeFields(startSeconds, into: &item)
        item["owner"] = owner
        item["due"] = due
        if done { item["done"] = true }
        return item
    }
}

public extension SessionOutline {
    /// An outline read from a session folder, with its status (`fresh` or
    /// `stale`; a missing outline has no `Loaded`).
    struct Loaded: Equatable, Sendable {
        public let outline: SessionOutline
        public let status: Status

        public init(outline: SessionOutline, status: Status) {
            self.outline = outline
            self.status = status
        }

        public var isStale: Bool { status == .stale }
    }
}

public extension SessionOutline {
    /// The outline in `folder` with its status, or `nil` when there is no
    /// readable `outline.json`. For the app, which owns the folder; tools
    /// outside it use `SessionStore.outline(of:)`, which checks paths.
    static func load(folder: URL) -> Loaded? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              let outline = SessionOutline(data: data)
        else { return nil }
        let transcript = try? Data(contentsOf: folder.appendingPathComponent(SessionFiles.transcriptFile))
        return Loaded(outline: outline, status: outline.status(transcript: transcript))
    }
}
