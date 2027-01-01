import Foundation
import Testing
import TranscribeerSessions

/// `outline.json`: the checks on an AI reply, reading the file, the hash
/// that marks a stale outline, and the fields it adds to `index.jsonl`.
struct SessionOutlineTests {
    private func draft(
        _ reply: String,
        maxSeconds: Double = 120,
        knownTags: [String] = SessionTags.builtIn,
        sessionTags: SessionTags = SessionTags(),
    ) throws -> SessionOutline.Draft {
        try SessionOutline.draft(reply: reply, maxSeconds: maxSeconds, knownTags: knownTags, sessionTags: sessionTags)
    }

    // MARK: - Reply checks

    @Test("A good reply keeps every field, and topics come in time order")
    func goodReply() throws {
        let result = try draft("""
            {"description": "The team set the go-live date.",
             "topics": [{"title": "Support", "start_seconds": 90, "end_seconds": 110, "summary": "One more person."},
                        {"title": "Go-live", "start_seconds": 0, "end_seconds": 20}],
             "decisions": [{"text": "Go live on March 10", "start_seconds": 14}],
             "action_items": [{"text": "Ask for a volunteer", "owner": "Maya", "due": "by Thursday",
                               "start_seconds": 101}],
             "keywords": ["go-live", "support"],
             "suggested_tags": ["1:1"]}
            """)
        #expect(result.topics.map(\.title) == ["Go-live", "Support"])
        let support = SessionOutline.Topic(
            title: "Support",
            startSeconds: 90,
            endSeconds: 110,
            summary: "One more person.",
        )
        #expect(result.topics[1] == support)
        #expect(result.decisions == [.init(text: "Go live on March 10", startSeconds: 14)])
        #expect(result.actionItems == [
            .init(text: "Ask for a volunteer", owner: "Maya", due: "by Thursday", startSeconds: 101),
        ])
        #expect(result.keywords == ["go-live", "support"])
        #expect(result.suggestedTags == ["1:1"])
        #expect(result.description == "The team set the go-live date.")
    }

    @Test("An item with a bad time is dropped: past the end, negative, not a number, end before start")
    func badTimes() throws {
        let result = try draft("""
            {"topics": [{"title": "Good", "start_seconds": 10},
                        {"title": "After the end", "start_seconds": 500},
                        {"title": "Negative", "start_seconds": -3},
                        {"title": "Text time", "start_seconds": "12"},
                        {"title": "Bool time", "start_seconds": true},
                        {"title": "Ends first", "start_seconds": 50, "end_seconds": 40},
                        {"title": "Ends late", "start_seconds": 50, "end_seconds": 900},
                        {"title": "No time"}],
             "decisions": [{"text": "Late", "start_seconds": 121.5}, {"text": "Kept", "start_seconds": 119.6}],
             "action_items": [{"text": "No time"}, {"text": "Kept", "start_seconds": 0}]}
            """)
        #expect(result.topics.map(\.title) == ["Good"])
        #expect(result.decisions == [.init(text: "Kept", startSeconds: 120)])
        #expect(result.actionItems.map(\.text) == ["Kept"])
    }

    @Test("Unknown fields are dropped and never reach the file")
    func unknownFields() throws {
        let result = try draft("""
            {"topics": [{"title": "One", "start_seconds": 1, "speaker_mood": "happy"}],
             "run_command": "rm -rf ~", "action_items": [{"text": "Do", "start_seconds": 2, "url": "x"}]}
            """)
        let outline = result.outline(
            createdAt: Date(),
            backend: "b",
            model: "m",
            transcriptSHA256: SessionOutline.sha256("t"),
        )
        let json = try #require(try JSONSerialization.jsonObject(with: outline.jsonData()) as? [String: Any])
        #expect(Set(json.keys) == [
            "version", "created_at", "backend", "model", "transcript_sha256",
            "topics", "decisions", "action_items", "keywords", "suggested_tags",
        ])
        #expect((json["topics"] as? [[String: Any]])?.first?.keys.sorted() == ["start_seconds", "title"])
        #expect((json["action_items"] as? [[String: Any]])?.first?.keys.sorted() == ["start_seconds", "text"])
    }

    @Test("Limits: 20 topics, 15 keywords, text on one line and cut")
    func limits() throws {
        let topics = (0..<30).map { #"{"title": "T\#($0)", "start_seconds": \#($0)}"# }.joined(separator: ",")
        let keywords = (0..<30).map { #""k\#($0)""# }.joined(separator: ",")
        let long = String(repeating: "word ", count: 100)
        let result = try draft("""
            {"topics": [\(topics), {"title": "Line\\nbreak\\u0007 here", "start_seconds": 0}],
             "keywords": [\(keywords), "K0"],
             "decisions": [{"text": "\(long)", "start_seconds": 1}]}
            """)
        #expect(result.topics.count == SessionOutline.Limits.topics)
        #expect(result.topics.first?.title == "T0")
        #expect(result.topics.contains { $0.title == "Line break here" })
        #expect(result.keywords.count == SessionOutline.Limits.keywords)
        #expect(result.decisions.first?.text.count == SessionOutline.Limits.textLength)
        #expect(result.decisions.first?.text.hasSuffix("…") == true)
    }

    @Test("Suggested tags: only tags that exist, in their spelling, not the session's and not removed")
    func suggestedTags() throws {
        var tags = SessionTags()
        tags.add("Customer")
        tags.remove("Interview")
        let result = try draft(
            #"""
            {"topics": [{"title": "T", "start_seconds": 0}],
             "suggested_tags": ["team SYNC", "customer", "interview", "Made up", "Team sync", "hiring"]}
            """#,
            knownTags: SessionTags.builtIn + ["Hiring"],
            sessionTags: tags,
        )
        #expect(result.suggestedTags == ["Team sync", "Hiring"])
    }

    @Test("A Markdown code fence around the JSON is allowed; other text is not")
    func codeFence() throws {
        let body = #"{"topics": [{"title": "T", "start_seconds": 0}]}"#
        #expect(try draft("```json\n\(body)\n```").topics.count == 1)
        #expect(try draft("```\n\(body)\n```").topics.count == 1)
        #expect(throws: SessionOutline.DraftError.notJSON) { try draft("Here it is: \(body)") }
        #expect(throws: SessionOutline.DraftError.notJSON) { try draft("[1, 2]") }
        #expect(throws: SessionOutline.DraftError.empty) { try draft(#"{"topics": []}"#) }
    }

    // MARK: - File

    @Test("The file reads back as written; a higher version or a damaged file reads as no outline")
    func fileRoundTrip() throws {
        let outline = SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "ollama",
            model: "llama3",
            transcriptSHA256: SessionOutline.sha256("text"),
            topics: [.init(title: "A", startSeconds: 1, endSeconds: 5, summary: "S")],
            decisions: [.init(text: "D", startSeconds: 2)],
            actionItems: [.init(text: "I", owner: "O", due: "soon", startSeconds: 3)],
            keywords: ["k"],
            suggestedTags: ["1:1"],
        )
        let data = try outline.jsonData()
        #expect(SessionOutline(data: data) == outline)

        var newer = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        newer["version"] = 2
        #expect(SessionOutline(data: try JSONSerialization.data(withJSONObject: newer)) == nil)
        #expect(SessionOutline(data: Data("not json".utf8)) == nil)
        #expect(SessionOutline(data: Data(#"{"topics": []}"#.utf8)) == nil)
    }

    @Test("The hash of the transcript tells fresh from stale; with no transcript the outline stays fresh")
    func status() {
        let outline = SessionOutline(
            createdAt: Date(),
            backend: "",
            model: "",
            transcriptSHA256: SessionOutline.sha256("[00:00 -> 00:01] A: hi"),
        )
        #expect(outline.status(transcript: Data("[00:00 -> 00:01] A: hi".utf8)) == .fresh)
        #expect(outline.status(transcript: Data("[00:00 -> 00:01] A: hello".utf8)) == .stale)
        #expect(outline.status(transcript: nil) == .fresh)
        #expect(SessionOutline.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // MARK: - Pinned session and index

    @Test("The pinned v0.5 outline reads, is fresh, and its times are inside its transcript")
    func pinned() throws {
        let store = SessionStore(root: PinnedSessions.folder)
        let record = try store.session(id: PinnedSessions.outline)
        let loaded = try #require(store.outline(of: record))
        #expect(loaded.status == .fresh)
        #expect(loaded.outline.topics.map(\.title) == ["Go-live date", "Weekend support rota", "Audit notes"])
        #expect(loaded.outline.actionItems.last?.startSeconds == 6005)
        let end = try #require(TranscriptParser.parse(store.transcript(of: record) ?? "").map(\.end).max())
        let times = loaded.outline.topics.map(\.startSeconds) + loaded.outline.actionItems.map(\.startSeconds)
        #expect(times.allSatisfy { Double($0 ?? 0) <= end })
        // Sessions from before outlines have none.
        #expect(store.outline(of: try store.session(id: PinnedSessions.current)) == nil)
        #expect(store.outlineStatus(of: try store.session(id: PinnedSessions.python)) == .missing)
    }

    @Test("An index line gets topics, keywords, the action item count and the outline status")
    func indexLine() throws {
        let store = SessionStore(root: PinnedSessions.folder)
        let record = try store.session(id: PinnedSessions.outline)
        let line = SessionIndex.line(for: record, durationSeconds: 6012, outline: store.outline(of: record))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["topics"] as? [String] == ["Go-live date", "Weekend support rota", "Audit notes"])
        #expect(json["keywords"] as? [String] == ["go-live date", "audit", "support rota"])
        #expect(json["action_items"] as? Int == 2)
        #expect(json["outline"] as? String == "fresh")

        let plain = SessionIndex.line(for: try store.session(id: PinnedSessions.current), durationSeconds: nil)
        let plainJSON = try #require(try JSONSerialization.jsonObject(with: Data(plain.utf8)) as? [String: Any])
        #expect(plainJSON["outline"] as? String == "missing")
        #expect(plainJSON["topics"] == nil)
    }

    @Test("A transcript changed by hand makes the outline stale")
    func staleAfterEdit() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let source = PinnedSessions.folder.appendingPathComponent(PinnedSessions.outline)
        let copy = temp.root.appendingPathComponent(PinnedSessions.outline)
        try FileManager.default.copyItem(at: source, to: copy)
        try "[00:00 -> 00:03] Maya Stone: Something else.".write(
            to: copy.appendingPathComponent("transcript.txt"),
            atomically: true,
            encoding: .utf8,
        )
        let store = SessionStore(root: temp.root)
        #expect(store.outlineStatus(of: try store.session(id: PinnedSessions.outline)) == .stale)
    }
}
