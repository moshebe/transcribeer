import Foundation
import Testing
@testable import TranscribeerSessions

/// The lines of `index.jsonl` (`SessionIndex`), read from the pinned sessions.
struct SessionIndexTests {
    let store = SessionStore(root: PinnedSessions.folder)

    private func line(_ id: String) throws -> (text: String, json: [String: Any]) {
        let record = try store.session(id: id)
        let text = SessionIndex.line(for: record, durationSeconds: store.durationSeconds(of: record))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return (text, json)
    }

    @Test("A current session has every known field, v and id first, on one line")
    func currentSession() throws {
        let (text, json) = try line(PinnedSessions.current)
        #expect(text.hasPrefix(#"{"v":1,"id":"v0.3-two-source","start":"2026-11-02T10:00:12.500Z","#))
        #expect(!text.contains("\n"))
        #expect(json["duration_seconds"] as? Int == 1_709)
        #expect(json["title"] as? String == "Budget review")
        #expect((json["tags"] as? [String])?.isEmpty == true)
        #expect(json["language"] as? String == "auto")
        #expect(json["description"] as? String
            == "The team reviewed the next quarter's budget and agreed to send it before Friday.")
        #expect(json["has_transcript"] as? Bool == true)
        #expect(json["has_summary"] as? Bool == true)
        #expect(json["outline"] as? String == "missing")
        let people = try #require(json["people"] as? [[String: Any]])
        #expect(people.map { $0["name"] as? String } == ["Dana Levi", "Alex Kim", "sam@example.com"])
        #expect(people.map { $0["from"] as? String } == ["seen", "seen", "invited"])
        #expect(people.map { $0["me"] as? Bool } == [nil, true, nil])
        // No notes, summary text, transcript or guest email with a name.
        #expect(!text.contains("Q4 numbers"))
        #expect(!text.contains("dana@example.com"))
    }

    @Test("Unknown values are left out: a Python-era session has no language, duration or description")
    func pythonSession() throws {
        let (_, json) = try line(PinnedSessions.python)
        #expect(json["tags"] as? [String] == ["weekly"])
        #expect(json["title"] as? String == "פגישת צוות")
        #expect(json["language"] == nil)
        #expect(json["duration_seconds"] == nil)
        #expect(json["description"] == nil)
        #expect((json["people"] as? [Any])?.isEmpty == true)
    }

    @Test("Tags with their order, and people with the user's edits")
    func tagsAndEdits() throws {
        #expect(try line("v0.4-tags").json["tags"] as? [String] == ["1:1", "hiring"])
        let people = try #require(try line(PinnedSessions.calendarChoice).json["people"] as? [[String: Any]])
        #expect(people.map { $0["name"] as? String } == ["Noa B.", "guest@example.org", "Omer Tal"])
        #expect(people.map { $0["from"] as? String } == ["invited", "invited", "added"])
    }

    @Test("A title with a line break or quotes stays on one line of valid JSON")
    func escaping() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let title = "Line one\nline \"two\" / \u{2028}end"
        try temp.addSession("s1", meta: ["name": title, "startedAt": "2026-11-02T10:00:00Z"])
        let record = try SessionStore(root: temp.root).session(id: "s1")
        let text = SessionIndex.line(for: record, durationSeconds: nil)
        #expect(!text.contains("\n"))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(json["title"] as? String == title)
    }

    @Test("The file is newest first, then id descending, with a line break after each line")
    func fileOrder() throws {
        let entries = try store.list().reversed().map { record in
            SessionIndex.Entry(record: record, durationSeconds: nil)
        }
        let text = try #require(String(bytes: SessionIndex.file(entries), encoding: .utf8))
        #expect(text.hasSuffix("}\n"))
        let ids = text.split(separator: "\n").compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? String
        }
        #expect(ids == store.list().map(\.id))
        #expect(SessionIndex.file([SessionIndex.Entry]()).isEmpty)
        #expect(SessionIndex.isOwnFile(SessionIndex.file(entries)))
        #expect(SessionIndex.isOwnFile(Data()))
        #expect(!SessionIndex.isOwnFile(Data("my notes\n".utf8)))
    }

    @Test("id(ofFolder:) takes only folders directly inside the sessions folder, also deleted ones")
    func idOfFolder() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let session = try temp.addSession("s1", meta: [:])
        let store = SessionStore(root: temp.root)
        #expect(store.id(ofFolder: session) == "s1")
        #expect(store.id(ofFolder: temp.root.appendingPathComponent("gone")) == "gone")
        #expect(store.id(ofFolder: session.appendingPathComponent("nested")) == nil)
        #expect(store.id(ofFolder: FileManager.default.temporaryDirectory.appendingPathComponent("s1")) == nil)
        #expect(store.id(ofFolder: temp.root.appendingPathComponent(".hidden")) == nil)
    }
}
