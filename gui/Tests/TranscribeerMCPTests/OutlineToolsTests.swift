import Foundation
import Testing
@testable import TranscribeerMCP
import TranscribeerSessions

/// The outline in `list_meetings` and `get_meeting`, and `list_action_items`.
struct OutlineToolsTests {
    let harness = ServerHarness(root: PinnedSessions.folder)

    @Test("list_meetings gives outline status and topics; query finds topics and keywords")
    func listMeetings() throws {
        let json = try harness.toolJSON("list_meetings", ["limit": 100])
        let meetings = try #require(json["meetings"] as? [[String: Any]])
        let withOutline = try #require(meetings.first { $0["id"] as? String == PinnedSessions.outline })
        #expect(withOutline["outline"] as? String == "fresh")
        #expect(withOutline["topics"] as? [String] == ["Go-live date", "Weekend support rota", "Audit notes"])
        let without = try #require(meetings.first { $0["id"] as? String == PinnedSessions.current })
        #expect(without["outline"] as? String == "missing")
        #expect(without["topics"] == nil)

        for query in ["ROTA", "audit", "Go-live check"] {
            let found = try harness.toolJSON("list_meetings", ["query": query])
            let ids = (found["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
            // The edited copy of the same meeting is found too.
            #expect(ids == [PinnedSessions.outlineEdited, PinnedSessions.outline], "query \(query)")
        }
    }

    @Test("get_meeting returns the outline with times; null when there is none")
    func getMeeting() throws {
        let json = try harness.toolJSON("get_meeting", ["id": PinnedSessions.outline])
        let outline = try #require(json["outline"] as? [String: Any])
        #expect(outline["stale"] == nil)
        let topics = try #require(outline["topics"] as? [[String: Any]])
        #expect(topics.first?["title"] as? String == "Go-live date")
        #expect(topics.last?["timestamp"] as? String == "100:05")
        #expect(topics.last?["start_seconds"] as? Int == 6005)
        let items = try #require(outline["action_items"] as? [[String: Any]])
        #expect(items.first?["owner"] as? String == "Maya Stone")
        #expect(items.first?["due"] as? String == "by Thursday")
        #expect((outline["decisions"] as? [[String: Any]])?.count == 1)
        #expect(outline["keywords"] as? [String] == ["go-live date", "audit", "support rota"])
        // Tag suggestions are for the user, in the app.
        #expect(outline["suggested_tags"] == nil)
        #expect(json["outline"] != nil)

        let older = try harness.toolJSON("get_meeting", ["id": PinnedSessions.current])
        #expect(older["outline"] is NSNull)
    }

    @Test("A stale outline comes with stale: true, in get_meeting and list_action_items")
    func stale() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let copy = temp.root.appendingPathComponent(PinnedSessions.outline)
        let source = PinnedSessions.folder.appendingPathComponent(PinnedSessions.outline)
        try FileManager.default.copyItem(at: source, to: copy)
        try "[00:00 -> 00:03] Maya Stone: Changed.".write(
            to: copy.appendingPathComponent("transcript.txt"),
            atomically: true,
            encoding: .utf8,
        )
        let stale = ServerHarness(root: temp.root)
        let meeting = try stale.toolJSON("get_meeting", ["id": PinnedSessions.outline])
        #expect((meeting["outline"] as? [String: Any])?["stale"] as? Bool == true)
        #expect(meeting["outline"] != nil)
        let items = try stale.toolJSON("list_action_items")
        #expect((items["action_items"] as? [[String: Any]])?.allSatisfy { $0["stale"] as? Bool == true } == true)
        let listed = try stale.toolJSON("list_meetings")
        #expect((listed["meetings"] as? [[String: Any]])?.first?["outline"] as? String == "stale")
    }

    @Test("list_action_items lists open items with their meeting, in time order, and counts meetings without outline")
    func listActionItems() throws {
        let json = try harness.toolJSON("list_action_items")
        let items = try #require(json["action_items"] as? [[String: Any]])
        // Newest meeting first (same start: id descending). The edited copy's done item is left out by
        // default, and its item with no time comes last in its meeting.
        #expect(items.map { $0["text"] as? String } == [
            "Send the audit notes to Maya", "Book the support rota meeting",
            "Ask the team for a weekend support volunteer", "Send the audit notes to Maya",
        ])
        #expect(items.map { $0["meeting_id"] as? String } == [
            PinnedSessions.outlineEdited, PinnedSessions.outlineEdited, PinnedSessions.outline, PinnedSessions.outline,
        ])
        #expect(items.allSatisfy { $0["done"] as? Bool == false })
        #expect(items[1]["start_seconds"] == nil, "an added item has no time")
        #expect(items[1]["timestamp"] == nil)
        #expect(items[2]["meeting_title"] as? String == "Go-live check-in")
        #expect(items[2]["meeting_start"] as? String == "2026-12-20T08:00:00Z")
        #expect(items.last?["timestamp"] as? String == "100:05")
        #expect(json["total"] as? Int == 4)
        #expect(json["truncated"] as? Bool == false)
        #expect(json["meetings_without_outline"] as? Int == 5)
    }

    @Test("list_action_items status: done gives the checked-off items, all gives both")
    func status() throws {
        let done = try harness.toolJSON("list_action_items", ["status": "done"])
        let doneItems = try #require(done["action_items"] as? [[String: Any]])
        #expect(doneItems.map { $0["text"] as? String } == ["Ask the team for a weekend support volunteer"])
        #expect(doneItems.first?["done"] as? Bool == true)
        #expect(doneItems.first?["meeting_id"] as? String == PinnedSessions.outlineEdited)
        let all = try harness.toolJSON("list_action_items", ["status": "all"])
        #expect(all["total"] as? Int == 5)
        let bad = try harness.callTool("list_action_items", ["status": "closed"])
        #expect(bad["isError"] as? Bool == true)
    }

    @Test("get_meeting of an edited outline gives done, edited_at, and no time for added items")
    func getEditedMeeting() throws {
        let json = try harness.toolJSON("get_meeting", ["id": PinnedSessions.outlineEdited])
        let outline = try #require(json["outline"] as? [String: Any])
        #expect(outline["edited_at"] as? String == "2026-12-21T07:15:00Z")
        let items = try #require(outline["action_items"] as? [[String: Any]])
        #expect(items.map { $0["done"] as? Bool } == [true, false, false])
        #expect(items.last?["start_seconds"] == nil)
        let topics = try #require(outline["topics"] as? [[String: Any]])
        #expect(topics.last?["title"] as? String == "Open questions")
        #expect(topics.last?["timestamp"] == nil)
        let decisions = try #require(outline["decisions"] as? [[String: Any]])
        #expect(decisions.last?["start_seconds"] == nil)
        let plain = try harness.toolJSON("get_meeting", ["id": PinnedSessions.outline])
        #expect((plain["outline"] as? [String: Any])?["edited_at"] == nil)
    }

    @Test(
        "list_action_items filters by owner, status, people, tags, dates and limit",
        arguments: [
            (["owner": "MAYA"], 2),
            (["owner": "kim"], 2),
            (["owner": "dana"], 0),
            (["owner": "maya", "status": "all"], 3),
            (["status": "done"], 1),
            (["status": "all"], 5),
            (["people": ["maya"]], 4),
            (["people": ["dana"]], 0),
            (["tags": ["1:1"]], 0),
            (["from": "2026-12-21"], 0),
            (["to": "2026-12-20"], 4),
            (["limit": 1], 1),
        ] as [([String: Any], Int)],
    )
    func filters(arguments: [String: Any], count: Int) throws {
        let json = try harness.toolJSON("list_action_items", arguments)
        #expect((json["action_items"] as? [[String: Any]])?.count == count)
    }

    @Test("list_action_items rejects unknown arguments and a bad limit")
    func badArguments() throws {
        for arguments: [String: Any] in [["query": "x"], ["limit": 0], ["limit": 1_000], ["owner": 3]] {
            let result = try harness.callTool("list_action_items", arguments)
            #expect(result["isError"] as? Bool == true, "\(arguments)")
        }
    }
}
