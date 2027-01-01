import Foundation
import Testing
@testable import TranscribeerMCP

/// The three tools on the pinned sessions plus generated ones. Times are
/// shown in UTC so the expected strings don't depend on the machine.
struct MeetingToolsTests {
    let harness = ServerHarness(root: PinnedSessions.folder)

    // MARK: - list_meetings

    @Test("list_meetings returns every pinned session with its fields")
    func listPinned() throws {
        let json = try harness.toolJSON("list_meetings")
        #expect(json["total"] as? Int == 7)
        #expect(json["nextCursor"] == nil)
        let meetings = try #require(json["meetings"] as? [[String: Any]])
        let budget = try #require(meetings.first { $0["id"] as? String == "v0.3-two-source" })
        #expect(budget["title"] as? String == "Budget review")
        #expect(budget["start"] as? String == "2026-11-02T10:00:12Z")
        #expect(budget["end"] as? String == "2026-11-02T10:28:41Z")
        #expect(budget["duration_seconds"] as? Int == 1_709)
        #expect(budget["participants"] as? [String] == ["Dana Levi", "Alex Kim"])
        #expect(budget["has_transcript"] as? Bool == true)
        #expect(budget["has_summary"] as? Bool == true)
        #expect((budget["description"] as? String)?.hasPrefix("The team reviewed") == true)
    }

    @Test("list_meetings filters by title text, case-insensitively")
    func listQuery() throws {
        let json = try harness.toolJSON("list_meetings", ["query": "BUDGET"])
        let ids = (json["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        #expect(ids == ["v0.3-two-source"])
    }

    @Test("list_meetings filters by date range; a day in `to` includes the whole day")
    func listDateRange() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let starts = [
            ("a", "2026-11-01T23:30:00Z"),
            ("b", "2026-11-02T00:00:00Z"),
            ("c", "2026-11-02T23:59:00Z"),
            ("d", "2026-11-03T00:00:00Z"),
        ]
        for (id, start) in starts {
            try temp.addSession(id, meta: ["name": id, "startedAt": start])
        }
        let harness = ServerHarness(root: temp.root)
        func ids(_ args: [String: Any]) throws -> [String] {
            try (harness.toolJSON("list_meetings", args)["meetings"] as? [[String: Any]] ?? [])
                .compactMap { $0["id"] as? String }
        }
        #expect(try ids(["from": "2026-11-02", "to": "2026-11-02"]) == ["c", "b"])
        #expect(try ids(["from": "2026-11-02T12:00:00Z"]) == ["d", "c"])
        #expect(try ids(["to": "2026-11-02T00:00:00Z"]) == ["b", "a"])
    }

    @Test("list_meetings pages with limit and cursor")
    func listPaging() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        for day in 1...5 {
            try temp.addSession("s\(day)", meta: ["startedAt": "2026-10-0\(day)T09:00:00Z"])
        }
        let harness = ServerHarness(root: temp.root)
        let first = try harness.toolJSON("list_meetings", ["limit": 2])
        #expect((first["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["s5", "s4"])
        #expect(first["total"] as? Int == 5)
        let cursor = try #require(first["nextCursor"] as? String)
        let second = try harness.toolJSON("list_meetings", ["limit": 2, "cursor": cursor])
        #expect((second["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["s3", "s2"])
        let last = try harness.toolJSON("list_meetings", ["limit": 2, "cursor": try #require(second["nextCursor"])])
        #expect((last["meetings"] as? [[String: Any]])?.count == 1)
        #expect(last["nextCursor"] == nil)
    }

    @Test(
        "Bad arguments are tool errors the model can read",
        arguments: [
            ["limit": 0],
            ["limit": 101],
            ["limit": 2.5],
            ["limit": true],
            ["limit": "10"],
            ["from": "yesterday"],
            ["from": "2026-11-05", "to": "2026-11-01"],
            ["cursor": "abc"],
            ["sort": "asc"],
        ] as [[String: Any]],
    )
    func listBadArguments(arguments: [String: Any]) throws {
        let result = try harness.callTool("list_meetings", arguments)
        #expect(result["isError"] as? Bool == true)
        #expect(!(ServerHarness.text(of: result) ?? "").isEmpty)
    }

    // MARK: - get_meeting

    @Test("get_meeting returns details, notes and summary but no transcript by default")
    func getMeeting() throws {
        let json = try harness.toolJSON("get_meeting", ["id": "v0.3-two-source"])
        #expect(json["title"] as? String == "Budget review")
        #expect(json["notes"] as? String == "Bring the Q4 numbers.")
        #expect((json["summary"] as? String)?.hasPrefix("## Overview") == true)
        #expect(json["transcript"] == nil)
        let participants = try #require(json["participants"] as? [[String: Any]])
        #expect(participants.first?["is_host"] as? Bool == true)
        #expect(participants.last?["is_me"] as? Bool == true)
        let event = try #require(json["calendar_event"] as? [String: Any])
        // A guest with a name comes without an email; the organizer by name.
        #expect(event["organizer"] as? String == "Dana Levi")
        let attendees = try #require(event["attendees"] as? [[String: Any]])
        #expect(attendees.count == 2)
        #expect(attendees.first?["name"] as? String == "Dana Levi")
        #expect(attendees.first?["email"] == nil)
        #expect(attendees.last?["email"] as? String == "sam@example.com")
    }

    @Test("get_meeting returns the picked event: time, invited names with the user's edits, location and agenda")
    func getMeetingCalendarChoice() throws {
        let json = try harness.toolJSON("get_meeting", ["id": PinnedSessions.calendarChoice])
        let event = try #require(json["calendar_event"] as? [String: Any])
        #expect(event["title"] as? String == "Launch planning")
        #expect(event["start"] as? String == "2026-11-09T14:00:00Z")
        #expect(event["end"] as? String == "2026-11-09T14:45:00Z")
        #expect(event["location"] as? String == "Room 3")
        #expect(event["agenda"] as? String == "Review the launch checklist.\nDecide the release date.")
        // Removed and nameless guests are left out; the rename and the added person show.
        #expect(event["invited"] as? [String] == ["Noa B.", "Omer Tal"])
        let listed = try harness.toolJSON("list_meetings", ["query": "launch"])
        let meeting = try #require((listed["meetings"] as? [[String: Any]])?.first)
        #expect(meeting["participants"] as? [String] == ["Noa B.", "guest@example.org", "Omer Tal"])
    }

    @Test("get_meeting leaves out calendar fields an older session does not have")
    func getMeetingOlderCalendar() throws {
        let json = try harness.toolJSON("get_meeting", ["id": "v0.3-two-source"])
        let event = try #require(json["calendar_event"] as? [String: Any])
        #expect(event["agenda"] == nil)
        #expect(event["location"] == nil)
        #expect(event["invited"] as? [String] == ["Dana Levi"])
        #expect(event["start"] as? String == "2026-11-02T10:00:00Z")
    }

    @Test("get_meeting includes a cleaned transcript on request")
    func getMeetingTranscript() throws {
        let json = try harness.toolJSON("get_meeting", ["id": "v0.1-python", "include_transcript": true])
        let transcript = try #require(json["transcript"] as? [String: Any])
        let text = try #require(transcript["text"] as? String)
        #expect(text.hasPrefix("[00:00] Speaker 1: בוקר טוב לכולם."))
        #expect(!text.contains("<|"), "Whisper tokens are removed")
        #expect(text.contains("[00:04] Speaker 2: בוקר טוב, נתחיל עם הדוח החודשי."), "wrapped lines are joined")
        #expect(transcript["next_offset"] is NSNull)
        #expect(transcript["total_chars"] as? Int == text.count)
    }

    @Test("A long transcript comes in pages that end on a line and add up to the whole text")
    func transcriptPaging() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let lines = (0..<400).map { index in
            "[\(String(format: "%02d:%02d", index / 60, index % 60)) -> 00:00] You: line \(index) of a long meeting"
        }
        try temp.addSession("long", meta: ["name": "Long"], files: ["transcript.txt": lines.joined(separator: "\n")])
        let harness = ServerHarness(root: temp.root)

        var offset = 0
        var pages: [String] = []
        while pages.count < 50 {
            let json = try harness.toolJSON("get_meeting", [
                "id": "long", "include_transcript": true, "transcript_offset": offset, "transcript_max_chars": 1_000,
            ])
            let page = try #require(json["transcript"] as? [String: Any])
            let text = try #require(page["text"] as? String)
            #expect(text.count <= 1_000)
            pages.append(text)
            guard let next = page["next_offset"] as? Int else { break }
            #expect(text.hasSuffix("\n"), "a page ends after a full line")
            offset = next
        }
        let whole = pages.joined()
        #expect(whole.components(separatedBy: "\n").count == 400)
        #expect(pages.count > 10)
    }

    @Test("get_meeting errors are tool errors: unknown id, traversal, offset past the end, no transcript")
    func getMeetingErrors() throws {
        let cases: [[String: Any]] = [
            [:],
            ["id": "missing"],
            ["id": "../v0.1-python"],
            ["id": "/etc/passwd"],
            ["id": "v0.3-two-source", "include_transcript": true, "transcript_offset": 1_000_000],
            ["id": "v0.3-two-source", "transcript_max_chars": 10],
        ]
        for arguments in cases {
            let result = try harness.callTool("get_meeting", arguments)
            #expect(result["isError"] as? Bool == true, "\(arguments)")
        }
        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("no-transcript", meta: ["name": "Draft"])
        let result = try ServerHarness(root: temp.root)
            .callTool("get_meeting", ["id": "no-transcript", "include_transcript": true])
        #expect(ServerHarness.text(of: result)?.contains("no transcript") == true)
    }

    // MARK: - search_meetings

    @Test("search_meetings finds transcript lines with timestamp and speaker")
    func searchTranscript() throws {
        let json = try harness.toolJSON("search_meetings", ["query": "before friday"])
        #expect(json["total_meetings"] as? Int == 1)
        let meeting = try #require((json["meetings"] as? [[String: Any]])?.first)
        #expect(meeting["id"] as? String == "v0.3-two-source")
        let snippets = try #require(meeting["snippets"] as? [[String: Any]])
        let line = try #require(snippets.first { $0["source"] as? String == "transcript" })
        #expect(line["timestamp"] as? String == "100:05")
        #expect(line["start_seconds"] as? Int == 6_005)
        #expect(line["speaker"] as? String == "Them")
        #expect((line["text"] as? String)?.contains("before Friday") == true)
    }

    @Test("search_meetings matches titles and summaries, ignores case and accents")
    func searchTitleAndSummary() throws {
        let json = try harness.toolJSON("search_meetings", ["query": "BÚDGET"])
        let meeting = try #require((json["meetings"] as? [[String: Any]])?.first)
        let sources = (meeting["snippets"] as? [[String: Any]])?.compactMap { $0["source"] as? String }
        #expect(sources?.first == "title")
        #expect(sources?.contains("summary") == true)
        #expect((sources?.count ?? 0) <= MeetingTools.Limits.snippetsPerMeeting)
        #expect(meeting["match_count"] as? Int ?? 0 >= 3)
    }

    @Test("search_meetings finds a phrase across a hard-wrapped transcript line, and misses absent words")
    func searchWrappedLine() throws {
        let json = try harness.toolJSON("search_meetings", ["query": "נתחיל עם הדוח"])
        let meeting = try #require((json["meetings"] as? [[String: Any]])?.first)
        #expect(meeting["id"] as? String == "v0.1-python")
        let line = (meeting["snippets"] as? [[String: Any]])?.first { $0["source"] as? String == "transcript" }
        #expect(line?["speaker"] as? String == "Speaker 2")
        #expect(line?["timestamp"] as? String == "00:04")

        let absent = try harness.toolJSON("search_meetings", ["query": "נתחיל zebra"])
        #expect(absent["total_meetings"] as? Int == 0)
    }

    @Test("search_meetings bounds the result count and says when it cut results")
    func searchLimit() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        for day in 1...4 {
            try temp.addSession("s\(day)", meta: ["name": "Standup \(day)", "startedAt": "2026-10-0\(day)T09:00:00Z"])
        }
        let json = try ServerHarness(root: temp.root).toolJSON("search_meetings", ["query": "standup", "limit": 2])
        #expect((json["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["s4", "s3"])
        #expect(json["total_meetings"] as? Int == 4)
        #expect(json["truncated"] as? Bool == true)
    }

    @Test("search_meetings needs a query of two or more characters")
    func searchShortQuery() throws {
        for arguments: [String: Any] in [[:], ["query": " a "], ["query": 5]] {
            #expect(try harness.callTool("search_meetings", arguments)["isError"] as? Bool == true)
        }
        let none = try harness.toolJSON("search_meetings", ["query": "no such words here"])
        #expect((none["meetings"] as? [Any])?.isEmpty == true)
    }
}
