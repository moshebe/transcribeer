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
            #expect(ids == [PinnedSessions.outline], "query \(query)")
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

    @Test("list_action_items lists items with their meeting, in time order, and counts meetings without outline")
    func listActionItems() throws {
        let json = try harness.toolJSON("list_action_items")
        let items = try #require(json["action_items"] as? [[String: Any]])
        #expect(items.map { $0["text"] as? String } == [
            "Ask the team for a weekend support volunteer", "Send the audit notes to Maya",
        ])
        #expect(items.first?["meeting_id"] as? String == PinnedSessions.outline)
        #expect(items.first?["meeting_title"] as? String == "Go-live check-in")
        #expect(items.first?["meeting_start"] as? String == "2026-12-20T08:00:00Z")
        #expect(items.last?["timestamp"] as? String == "100:05")
        #expect(json["total"] as? Int == 2)
        #expect(json["truncated"] as? Bool == false)
        #expect(json["meetings_without_outline"] as? Int == 5)
    }

    @Test(
        "list_action_items filters by owner, people, tags, dates and limit",
        arguments: [
            (["owner": "MAYA"], 1),
            (["owner": "kim"], 1),
            (["owner": "dana"], 0),
            (["people": ["maya"]], 2),
            (["people": ["dana"]], 0),
            (["tags": ["1:1"]], 0),
            (["from": "2026-12-21"], 0),
            (["to": "2026-12-20"], 2),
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
