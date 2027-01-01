import Foundation
import Testing
import TranscribeerSessions

/// Edits of an outline by the user: done items, text, add and delete, the
/// edited file shape, and what an older reader and the AI checks see of it.
struct SessionOutlineEditTests {
    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    static var sample: SessionOutline {
        SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            backend: "ollama",
            model: "llama3",
            transcriptSHA256: "abc",
            topics: [.init(title: "Go-live", startSeconds: 0, endSeconds: 20), .init(title: "Rota", startSeconds: 90)],
            decisions: [.init(text: "Go live in March", startSeconds: 14)],
            actionItems: [
                .init(text: "Ask for a volunteer", owner: "Maya", due: "by Thursday", startSeconds: 101),
                .init(text: "Send the notes", owner: "Speaker 2", startSeconds: 60),
            ],
            keywords: ["go-live"],
            suggestedTags: ["1:1"],
        )
    }

    /// The result of a mutating call, for `#expect`.
    private func did(_ changed: Bool) -> Bool { changed }

    // MARK: - Done

    @Test("Checking an item marks it done and the outline edited; the same state again changes nothing")
    func done() {
        var outline = Self.sample
        #expect(did(outline.setDone(true, actionItem: 0, at: Self.date)))
        #expect(outline.actionItems[0].done)
        #expect(outline.doneCount == 1)
        #expect(outline.editedAt == Self.date)
        #expect(!did(outline.setDone(true, actionItem: 0, at: Date())))
        #expect(outline.editedAt == Self.date)
        #expect(!did(outline.setDone(true, actionItem: 9)))
        #expect(did(outline.setDone(false, actionItem: 0)))
        #expect(outline.doneCount == 0)
    }

    // MARK: - Text

    @Test("An edit cleans the text like a file read; an empty text changes nothing; empty owner removes it")
    func update() {
        var outline = Self.sample
        let item = SessionOutline.ItemID(.actionItem, 0)
        let messy = SessionOutline.ItemText(text: "  Ask\nthe team  ", owner: "  ", due: "Friday")
        #expect(did(outline.update(item, to: messy, at: Self.date)))
        #expect(outline.actionItems[0].text == "Ask the team")
        #expect(outline.actionItems[0].owner == nil)
        #expect(outline.actionItems[0].due == "Friday")
        #expect(outline.actionItems[0].startSeconds == 101, "the time stays")
        #expect(outline.editedAt == Self.date)

        var untouched = Self.sample
        #expect(!did(untouched.update(item, to: .init(text: "   ", owner: "Maya", due: "by Thursday"))))
        #expect(!did(untouched.update(item, to: .init(text: "Ask for a volunteer", owner: "Maya", due: "by Thursday"))))
        #expect(untouched.editedAt == nil)
        #expect(!did(untouched.update(.init(.decision, 5), to: .init(text: "Nothing"))))

        #expect(did(outline.update(.init(.topic, 1), to: .init(text: "Weekend rota", owner: "ignored"))))
        #expect(outline.topics[1].title == "Weekend rota")
        #expect(did(outline.update(.init(.decision, 0), to: .init(text: "Go live in April"))))
        #expect(outline.decisions[0].text == "Go live in April")
    }

    @Test("Text is cut at the limit of its field")
    func limits() {
        var outline = Self.sample
        let long = String(repeating: "a", count: 500)
        outline.update(.init(.topic, 0), to: .init(text: long))
        #expect(outline.topics[0].title.count == SessionOutline.Limits.titleLength)
        outline.update(.init(.actionItem, 0), to: .init(text: long, owner: long, due: long))
        #expect(outline.actionItems[0].text.count == SessionOutline.Limits.textLength)
        #expect(outline.actionItems[0].owner?.count == SessionOutline.Limits.nameLength)
        #expect(outline.actionItems[0].due?.count == SessionOutline.Limits.dueLength)
    }

    // MARK: - Add and delete

    @Test("An added item has no time and goes last; a full list or an empty text adds nothing")
    func add() {
        var outline = Self.sample
        let added = outline.add(.actionItem, .init(text: "Book a room", owner: "Alex"), at: Self.date)
        #expect(added == .init(.actionItem, 2))
        #expect(outline.actionItems[2] == .init(text: "Book a room", owner: "Alex", startSeconds: nil))
        #expect(outline.editedAt == Self.date)
        #expect(did(outline.add(.topic, .init(text: "Open questions")) == .init(.topic, 2)))
        #expect(outline.topics[2].startSeconds == nil)
        #expect(outline.add(.decision, .init(text: " ")) == nil)

        var full = Self.sample
        for index in 0..<(SessionOutline.Limits.decisions - 1) {
            full.add(.decision, .init(text: "Decision \(index)"))
        }
        #expect(!full.canAdd(.decision))
        #expect(full.add(.decision, .init(text: "One too many")) == nil)
    }

    @Test("Delete removes one item and marks the outline edited")
    func delete() {
        var outline = Self.sample
        #expect(did(outline.delete(.init(.actionItem, 0), at: Self.date)))
        #expect(outline.actionItems.map(\.text) == ["Send the notes"])
        #expect(outline.editedAt == Self.date)
        #expect(!did(outline.delete(.init(.topic, 7))))
        #expect(did(outline.delete(.init(.topic, 0))))
        #expect(did(outline.delete(.init(.decision, 0))))
        #expect(outline.decisions.isEmpty)
    }

    @Test("A speaker rename changes the owners with the old name, and is not a user edit")
    func renameOwner() {
        var outline = Self.sample
        #expect(did(outline.renameOwner("speaker 2", to: "Dana Levi")))
        #expect(outline.actionItems.map(\.owner) == ["Maya", "Dana Levi"])
        #expect(outline.editedAt == nil)
        #expect(!did(outline.renameOwner("Nobody", to: "Dana")))
        #expect(!did(outline.renameOwner("Maya", to: "  ")))
    }

    // MARK: - File

    @Test("An edited outline writes version 1 with edited_at, done and untimed, and reads back the same")
    func roundTrip() throws {
        var outline = Self.sample
        outline.setDone(true, actionItem: 1, at: Self.date)
        outline.add(.actionItem, .init(text: "Book a room"), at: Self.date)
        outline.add(.topic, .init(text: "Open questions"), at: Self.date)
        outline.add(.decision, .init(text: "Keep the rota"), at: Self.date)
        let data = try outline.jsonData()
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["version"] as? Int == 1)
        #expect(json["edited_at"] as? String == "2027-01-15T08:00:00.000Z")
        let items = try #require(json["action_items"] as? [[String: Any]])
        #expect(items[0]["done"] == nil, "an open item writes no done key")
        #expect(items[1]["done"] as? Bool == true)
        #expect(items[2]["untimed"] as? Bool == true)
        #expect(items[2]["start_seconds"] as? Int == 0, "an older reader keeps the item")

        let read = try #require(SessionOutline(data: data))
        #expect(read == outline)
        #expect(read.topics.map(\.title) == ["Go-live", "Rota", "Open questions"])
    }

    @Test("An outline the user never changed writes no new keys")
    func noNewKeys() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: Self.sample.jsonData()) as? [String: Any])
        #expect(json["edited_at"] == nil)
        let items = try #require(json["action_items"] as? [[String: Any]])
        #expect(items.allSatisfy { $0["done"] == nil && $0["untimed"] == nil })
    }

    @Test("A topic with no time comes after the timed ones, in file order")
    func untimedTopicsLast() throws {
        let data = Data("""
            {"version": 1, "topics": [
              {"title": "Added one", "start_seconds": 0, "untimed": true},
              {"title": "Late", "start_seconds": 90},
              {"title": "Added two", "start_seconds": 0, "untimed": true},
              {"title": "Early", "start_seconds": 0}]}
            """.utf8)
        let outline = try #require(SessionOutline(data: data))
        #expect(outline.topics.map(\.title) == ["Early", "Late", "Added one", "Added two"])
        #expect(outline.topics.map(\.startSeconds) == [0, 90, nil, nil])
    }

    @Test("An AI reply can't mark an item done or without a time")
    func replyHasNoUserFields() throws {
        let draft = try SessionOutline.draft(
            reply: """
                {"topics": [{"title": "Go-live", "start_seconds": 0}],
                 "action_items": [{"text": "Done by the AI", "start_seconds": 5, "done": true},
                                  {"text": "No time", "untimed": true}],
                 "edited_at": "2026-01-01T00:00:00.000Z"}
                """,
            maxSeconds: 60,
            knownTags: [],
            sessionTags: SessionTags(),
        )
        #expect(draft.actionItems == [.init(text: "Done by the AI", startSeconds: 5)])
        let outline = draft.outline(createdAt: Self.date, backend: "b", model: "m", transcriptSHA256: "")
        #expect(outline.editedAt == nil)
    }

    @Test("The pinned edited session reads with its done and added items, as the file says")
    func pinnedEdited() throws {
        let folder = PinnedSessions.folder.appendingPathComponent(PinnedSessions.outlineEdited)
        let loaded = try #require(SessionOutline.load(folder: folder))
        #expect(loaded.status == .fresh, "the edit keeps the transcript hash")
        let outline = loaded.outline
        #expect(outline.isEdited)
        #expect(outline.actionItems.map(\.done) == [true, false, false])
        #expect(outline.actionItems.map(\.startSeconds) == [101, 6005, nil])
        #expect(outline.decisions.last == .init(text: "Keep the weekend rota for one more month", startSeconds: nil))
        #expect(outline.topics.last?.title == "Open questions")
        #expect(outline.topics.last?.startSeconds == nil)
    }

    @Test("index.jsonl counts the open action items of an edited outline")
    func indexCountsOpenItems() throws {
        let store = SessionStore(root: PinnedSessions.folder)
        let record = try store.session(id: PinnedSessions.outlineEdited)
        let line = SessionIndex.line(for: record, durationSeconds: nil, outline: store.outline(of: record))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["action_items"] as? Int == 3)
        #expect(json["action_items_open"] as? Int == 2)
    }

    // MARK: - Split

    @Test("A split keeps done items and edited_at; items with no time stay in the first part")
    func partition() throws {
        var outline = Self.sample
        outline.setDone(true, actionItem: 0, at: Self.date)
        outline.add(.actionItem, .init(text: "Book a room"), at: Self.date)
        outline.add(.decision, .init(text: "Keep the rota"), at: Self.date)
        let halves = outline.partition(at: 80, leftSHA256: "left", rightSHA256: "right")
        let left = try #require(halves.left)
        let right = try #require(halves.right)
        #expect(left.actionItems.map(\.text) == ["Send the notes", "Book a room"])
        #expect(left.decisions.map(\.text) == ["Go live in March", "Keep the rota"])
        #expect(right.actionItems == [
            .init(text: "Ask for a volunteer", owner: "Maya", due: "by Thursday", startSeconds: 21, done: true),
        ])
        #expect(left.editedAt == Self.date)
        #expect(right.editedAt == Self.date)
    }

    @Test("A split half with action items but no topic keeps its items")
    func partitionWithoutTopics() throws {
        var outline = Self.sample
        outline.topics = [.init(title: "Only early", startSeconds: 0)]
        let halves = outline.partition(at: 80, leftSHA256: "left", rightSHA256: "right")
        let right = try #require(halves.right)
        #expect(right.topics.isEmpty)
        #expect(right.actionItems.map(\.text) == ["Ask for a volunteer"])
    }
}
