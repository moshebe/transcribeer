import Foundation

public extension SessionOutline {
    /// The rules every outline meets, for an AI reply and for a file read
    /// from disk alike:
    ///
    /// - Known fields only: other keys are dropped.
    /// - Text is one line, trimmed and cut to its limit; an entry with no
    ///   text is dropped.
    /// - A time is a whole number of seconds, not negative, and with
    ///   `maxSeconds` not after the end of the transcript. An entry with a
    ///   bad time is dropped; a topic's bad `end_seconds` drops the topic.
    /// - Topics come in time order, at most `Limits.topics`; topics with no
    ///   time come last, in file order. Lists are cut at their limit.
    /// - The fields only the user sets (`done`, `untimed`) are read from a
    ///   file only, never from an AI reply.
    struct Check: Sendable {
        /// End of the transcript in seconds. `nil` skips the bound (reading
        /// a file, where the transcript may have changed or gone).
        public let maxSeconds: Double?
        /// Read `done` and `untimed`: true for a file, false for an AI reply.
        public let readsUserFields: Bool

        public init(maxSeconds: Double?, readsUserFields: Bool = false) {
            self.maxSeconds = maxSeconds
            self.readsUserFields = readsUserFields
        }

        /// Fill the lists of `outline` from a JSON object.
        func fill(_ outline: inout SessionOutline, from json: [String: Any]) {
            outline.topics = Array(Self.timeOrder(objects(json["topics"]).compactMap(topic)).prefix(Limits.topics))
            outline.decisions = Array(objects(json["decisions"]).compactMap(decision).prefix(Limits.decisions))
            outline.actionItems = Array(
                objects(json["action_items"]).compactMap(actionItem).prefix(Limits.actionItems),
            )
            outline.keywords = Self.uniqueTexts(json["keywords"], max: Limits.keywordLength, count: Limits.keywords)
            outline.suggestedTags = Self.uniqueTexts(
                json["suggested_tags"],
                max: SessionTags.maxLength,
                count: Limits.suggestedTags,
            )
        }

        /// Topics by start time, stable; topics with no time last.
        static func timeOrder(_ topics: [Topic]) -> [Topic] {
            topics.enumerated().sorted { lhs, rhs in
                switch (lhs.element.startSeconds, rhs.element.startSeconds) {
                case let (left?, right?) where left != right: left < right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }.map(\.element)
        }

        /// The start of an item: `nil` (no time) for an item the user added
        /// (`untimed: true` in a file); `.none` drops the item.
        private func start(_ raw: [String: Any]) -> Int?? {
            if readsUserFields, raw["untimed"] as? Bool == true { return .some(nil) }
            return seconds(raw["start_seconds"]).map { .some($0) }
        }

        func topic(_ raw: [String: Any]) -> Topic? {
            guard let title = Self.text(raw["title"], max: Limits.titleLength),
                  let start = start(raw)
            else { return nil }
            var end: Int?
            if let start, raw["end_seconds"] != nil, !(raw["end_seconds"] is NSNull) {
                guard let value = seconds(raw["end_seconds"]), value >= start else { return nil }
                end = value
            }
            return Topic(
                title: title,
                startSeconds: start,
                endSeconds: end,
                summary: Self.text(raw["summary"], max: Limits.textLength),
            )
        }

        func decision(_ raw: [String: Any]) -> Decision? {
            guard let text = Self.text(raw["text"], max: Limits.textLength),
                  let start = start(raw)
            else { return nil }
            return Decision(text: text, startSeconds: start)
        }

        func actionItem(_ raw: [String: Any]) -> ActionItem? {
            guard let text = Self.text(raw["text"], max: Limits.textLength),
                  let start = start(raw)
            else { return nil }
            return ActionItem(
                text: text,
                owner: Self.text(raw["owner"], max: Limits.nameLength),
                due: Self.text(raw["due"], max: Limits.dueLength),
                startSeconds: start,
                done: readsUserFields && raw["done"] as? Bool == true,
            )
        }

        /// A whole number of seconds inside the transcript, else `nil`.
        /// Accepts a JSON number only: `"12"` is not a time.
        func seconds(_ raw: Any?) -> Int? {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = SessionFiles.validSeconds(number.doubleValue)
            else { return nil }
            if let maxSeconds, value > maxSeconds.rounded(.up) { return nil }
            return Int(value.rounded())
        }

        private func objects(_ raw: Any?) -> [[String: Any]] {
            (raw as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        }

        /// One line of text: control characters and line breaks made
        /// spaces, runs of space made one, cut to `max` characters. `nil`
        /// for no text or a value that isn't a string.
        static func text(_ raw: Any?, max: Int) -> String? {
            guard let string = raw as? String else { return nil }
            let words = string.unicodeScalars
                .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
                .joined()
                .split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty else { return nil }
            let line = words.joined(separator: " ")
            guard line.count > max else { return line }
            return String(line.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }

        /// Strings of a JSON array, each once (without case), at most `count`.
        static func uniqueTexts(_ raw: Any?, max: Int, count: Int) -> [String] {
            var keys: Set<String> = []
            let texts = (raw as? [Any] ?? []).compactMap { text($0, max: max) }
            return Array(texts.filter { keys.insert($0.lowercased()).inserted }.prefix(count))
        }
    }

    /// An outline reply from the AI, checked, before the app adds where it
    /// came from. `description` is the one sentence for the sidebar.
    struct Draft: Equatable, Sendable {
        public var topics: [Topic]
        public var decisions: [Decision]
        public var actionItems: [ActionItem]
        public var keywords: [String]
        public var suggestedTags: [String]
        public var description: String?

        /// The outline with its source. `transcript` is the text the
        /// outline was made from.
        /// The outline, tied to the transcript by `transcriptSHA256`: the
        /// SHA-256 of the bytes of `transcript.txt` on disk (`SessionOutline.sha256(_:)`
        /// of the file data), not of the text the AI got, which has the speaker names.
        public func outline(
            createdAt: Date,
            backend: String,
            model: String,
            transcriptSHA256: String,
        ) -> SessionOutline {
            SessionOutline(
                createdAt: createdAt,
                backend: backend,
                model: model,
                transcriptSHA256: transcriptSHA256,
                topics: topics,
                decisions: decisions,
                actionItems: actionItems,
                keywords: keywords,
                suggestedTags: suggestedTags,
            )
        }
    }

    enum DraftError: LocalizedError, Equatable {
        case notJSON
        case empty

        public var errorDescription: String? {
            switch self {
            case .notJSON: "The outline reply is not a JSON object."
            case .empty: "The outline reply has no topics."
            }
        }
    }

    /// Check a model reply. The reply is untrusted: it came from a model that
    /// read the transcript.
    ///
    /// - `reply`: the model's text. A Markdown code fence around the JSON is
    ///   allowed; any other text is not.
    /// - `maxSeconds`: end of the transcript, in seconds.
    /// - `knownTags`: every tag that exists. A suggestion that is not one of
    ///   them is dropped, and the suggestion takes the existing spelling.
    /// - `sessionTags`: the session's tags; a suggestion in `tags` or
    ///   `removed_tags` is dropped.
    static func draft(
        reply: String,
        maxSeconds: Double,
        knownTags: [String],
        sessionTags: SessionTags,
    ) throws -> Draft {
        guard let data = jsonBody(of: reply).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw DraftError.notJSON }
        var outline = SessionOutline(createdAt: Date(), backend: "", model: "", transcriptSHA256: "")
        Check(maxSeconds: maxSeconds).fill(&outline, from: json)
        guard !outline.topics.isEmpty else { throw DraftError.empty }

        var taken: Set<String> = []
        let suggestions = outline.suggestedTags.compactMap { suggestion -> String? in
            guard let known = knownTags.first(where: { SessionTags.same($0, suggestion) }),
                  !sessionTags.contains(known), !sessionTags.isRemoved(known),
                  taken.insert(SessionTags.key(known)).inserted
            else { return nil }
            return known
        }
        return Draft(
            topics: outline.topics,
            decisions: outline.decisions,
            actionItems: outline.actionItems,
            keywords: outline.keywords,
            suggestedTags: suggestions,
            description: Check.text(json["description"], max: Limits.textLength),
        )
    }

    /// The JSON inside a reply: the reply itself, or the body of one
    /// Markdown code fence around it.
    private static func jsonBody(of reply: String) -> String {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```"), text.hasSuffix("```"), text.count >= 6 else { return text }
        text = String(text.dropFirst(3).dropLast(3))
        if let newline = text.firstIndex(of: "\n") {
            let label = text[..<newline].trimmingCharacters(in: .whitespaces)
            if label.isEmpty || label.allSatisfy(\.isLetter) { text = String(text[text.index(after: newline)...]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
