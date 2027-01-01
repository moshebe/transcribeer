import Foundation
import Testing
@testable import TranscribeerMCP
@testable import TranscribeerSessions

/// `get_meeting` with a time range and `search_meetings` with `match`.
struct MeetingLookupTests {
    let harness = ServerHarness(root: PinnedSessions.folder)

    // MARK: - Today's calls

    @Test("A search without match returns the same keys and values as match: phrase")
    func phraseUnchanged() throws {
        let plain = try harness.toolJSON("search_meetings", ["query": "budget"])
        let phrase = try harness.toolJSON("search_meetings", ["query": "budget", "match": "phrase"])
        #expect(Set(plain.keys) == ["query", "meetings", "total_meetings", "truncated"])
        #expect(NSDictionary(dictionary: plain) == NSDictionary(dictionary: phrase))
        let meeting = try #require((plain["meetings"] as? [[String: Any]])?.first)
        #expect(Set(meeting.keys) == ["id", "title", "start", "tags", "people", "match_count", "snippets"])
    }

    @Test("A phrase search still needs the words next to each other")
    func phraseStaysPhrase() throws {
        let phrase = try harness.toolJSON("search_meetings", ["query": "budget friday"])
        #expect(phrase["total_meetings"] as? Int == 0)
        let all = try harness.toolJSON("search_meetings", ["query": "budget friday", "match": "all"])
        #expect(all["total_meetings"] as? Int == 1)
    }

    // MARK: - get_meeting range

    private func range(_ arguments: [String: Any], id: String = PinnedSessions.current) throws -> [String: Any] {
        var arguments = arguments
        arguments["id"] = id
        let json = try harness.toolJSON("get_meeting", arguments)
        return try #require(json["transcript"] as? [String: Any])
    }

    @Test("transcript_from takes a snippet's start_seconds or MM:SS past 99 minutes")
    func rangeFromSnippet() throws {
        for from: Any in [6_005, "100:05", "1:40:05", 6_005.0] {
            let page = try range(["transcript_from": from])
            #expect(page["text"] as? String == "[100:05] Them: Please send it to me before Friday.", "\(from)")
            #expect(page["returned_lines"] as? Int == 1)
            #expect(page["next_from_seconds"] is NSNull)
            #expect(page["from_seconds"] as? Int == 6_005)
            #expect(page["to_seconds"] is NSNull)
        }
    }

    @Test("A range returns the lines that overlap it; a line that ends at from is left out")
    func rangeOverlap() throws {
        func starts(_ arguments: [String: Any]) throws -> [String] {
            let text = try range(arguments)["text"] as? String ?? ""
            return text.split(separator: "\n").map { String($0.prefix(7)) }
        }
        #expect(try starts(["transcript_to": "00:14"]) == ["[00:00]", "[00:07]"])
        #expect(try starts(["transcript_from": 10, "transcript_to": 20]) == ["[00:07]", "[00:15]"])
        #expect(try starts(["transcript_from": 14, "transcript_to": 20]) == ["[00:15]"])
        #expect(try starts(["transcript_from": 2_000, "transcript_to": 3_000]).isEmpty)
    }

    @Test("A range works on a Python-era transcript with Whisper tokens and wrapped lines")
    func rangePython() throws {
        let page = try range(["transcript_from": "00:04", "transcript_to": "00:05"], id: PinnedSessions.python)
        #expect(page["text"] as? String == "[00:04] Speaker 2: בוקר טוב, נתחיל עם הדוח החודשי.")
    }

    @Test("A long range comes in pages that end on a line and reach every line")
    func rangePaging() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        // Two lines in each second, as with two speakers, so a page can end
        // inside one second.
        let lines = (0..<400).map { index in
            let second = index / 2
            let stamp = String(format: "%02d:%02d", second / 60, second % 60)
            return "[\(stamp) -> \(stamp)] You: line \(index) of a long meeting with some more words"
        }
        try temp.addSession("long", meta: ["name": "Long"], files: ["transcript.txt": lines.joined(separator: "\n")])
        let harness = ServerHarness(root: temp.root)

        var from = 0
        var seen: Set<String> = []
        var calls = 0
        while calls < 100 {
            calls += 1
            let json = try harness.toolJSON("get_meeting", [
                "id": "long", "transcript_from": from, "transcript_max_chars": 1_000,
            ])
            let page = try #require(json["transcript"] as? [String: Any])
            let text = try #require(page["text"] as? String)
            #expect(text.count <= 1_000)
            seen.formUnion(text.split(separator: "\n").map(String.init))
            guard let next = page["next_from_seconds"] as? Int else { break }
            #expect(next > from, "paging moves on")
            from = next
        }
        #expect(seen.count == 400)
        #expect(calls > 5)
    }

    @Test(
        "Bad range arguments are tool errors",
        arguments: [
            ["transcript_from": 10, "transcript_offset": 0],
            ["transcript_from": 20, "transcript_to": 10],
            ["transcript_from": 10, "include_transcript": false],
            ["transcript_from": -5],
            ["transcript_from": true],
            ["transcript_from": "1:2"],
            ["transcript_from": "00:75"],
            ["transcript_from": "ten"],
            ["transcript_to": "１０"],
            ["transcript_from": 20_000_000],
        ] as [[String: Any]],
    )
    func rangeErrors(arguments: [String: Any]) throws {
        var arguments = arguments
        arguments["id"] = PinnedSessions.current
        let result = try harness.callTool("get_meeting", arguments)
        #expect(result["isError"] as? Bool == true)
        #expect(!(ServerHarness.text(of: result) ?? "").isEmpty)
    }

    @Test("A transcript without timestamps can't be read by time")
    func rangeWithoutTimestamps() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("plain", meta: ["name": "Plain"], files: ["transcript.txt": "Just some text."])
        let result = try ServerHarness(root: temp.root)
            .callTool("get_meeting", ["id": "plain", "transcript_from": 0])
        #expect(ServerHarness.text(of: result)?.contains("no timestamps") == true)
    }

    // MARK: - search_meetings match

    private func wordSessions() throws -> TempSessions {
        let temp = try TempSessions()
        try temp.addSession("spread", meta: ["name": "Spread", "startedAt": "2026-10-03T09:00:00Z"], files: [
            "transcript.txt": "[00:01 -> 00:05] You: The budget is ready.\n[00:09 -> 00:12] Them: Hiring waits.",
        ])
        try temp.addSession("together", meta: ["name": "Together", "startedAt": "2026-10-02T09:00:00Z"], files: [
            "transcript.txt": "[00:01 -> 00:05] You: Nothing yet.\n[01:00 -> 01:05] Them: Budgets for hiring are set.",
        ])
        try temp.addSession("one-word", meta: ["name": "One word", "startedAt": "2026-10-04T09:00:00Z"], files: [
            "summary.md": "The budget grew.",
        ])
        return temp
    }

    private func ids(_ json: [String: Any]) -> [String] {
        (json["meetings"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    @Test("match all: words in different lines count; more words in one line comes first")
    func matchAll() throws {
        let temp = try wordSessions()
        defer { temp.remove() }
        let json = try ServerHarness(root: temp.root)
            .toolJSON("search_meetings", ["query": "budget hiring", "match": "all"])
        #expect(ids(json) == ["together", "spread"])
        #expect(json["match"] as? String == "all")
        #expect(json["words"] as? [String] == ["budget", "hiring"])
        let together = try #require((json["meetings"] as? [[String: Any]])?.first)
        #expect(together["matched_words"] as? [String] == ["budget", "hiring"])
        let snippet = try #require((together["snippets"] as? [[String: Any]])?.first)
        #expect(snippet["start_seconds"] as? Int == 60)
        #expect(snippet["speaker"] as? String == "Them")
        #expect((snippet["text"] as? String)?.contains("Budgets for hiring") == true)
    }

    @Test("match any: one word is enough; more of the words comes first, then newest")
    func matchAny() throws {
        let temp = try wordSessions()
        defer { temp.remove() }
        let json = try ServerHarness(root: temp.root)
            .toolJSON("search_meetings", ["query": "budget hiring", "match": "any", "limit": 2])
        #expect(ids(json) == ["together", "spread"])
        #expect(json["total_meetings"] as? Int == 3)
        #expect(json["truncated"] as? Bool == true)
        let all = try ServerHarness(root: temp.root)
            .toolJSON("search_meetings", ["query": "budget hiring", "match": "any"])
        let last = try #require((all["meetings"] as? [[String: Any]])?.last)
        #expect(last["id"] as? String == "one-word")
        #expect(last["matched_words"] as? [String] == ["budget"])
        #expect((last["snippets"] as? [[String: Any]])?.first?["source"] as? String == "summary")
    }

    @Test(
        "Hebrew words: prefix letters, points, final letters and quote marks",
        arguments: [
            ("תקציב", true), // after ו and ה
            ("שלום", true), // text has points
            ("שָׁלוֹם", true), // query has points
            ("דרך", true), // final letter, longer word
            ("צהל", true), // text has gershayim
            ("צה\"ל", true), // query has a quote mark
            ("קציב", false), // ת is not a prefix letter
            ("והתקציב", true), // the whole word as typed
            ("התקציב", true),
            ("תקציבים", false), // the query word is longer than the text word
        ],
    )
    func hebrew(query: String, found: Bool) throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("he", meta: ["name": "פגישה"], files: [
            "transcript.txt": "[00:01 -> 00:05] דנה: והתקציב מוכן.\n"
                + "[00:06 -> 00:09] אבי: שָׁלוֹם לכולם, יש דרכים חדשות בצה״ל.",
        ])
        let json = try ServerHarness(root: temp.root).toolJSON("search_meetings", ["query": query, "match": "all"])
        #expect((json["total_meetings"] as? Int == 1) == found, "\(query)")
    }

    @Test("Bad match arguments and queries without a usable word are tool errors")
    func matchErrors() throws {
        let cases: [[String: Any]] = [
            ["query": "budget", "match": "some"],
            ["query": "budget", "match": true],
            ["query": "a b c", "match": "all"],
            ["query": "?! --", "match": "any"],
            ["query": (1...21).map { "word\($0)" }.joined(separator: " "), "match": "any"],
        ]
        for arguments in cases {
            #expect(try harness.callTool("search_meetings", arguments)["isError"] as? Bool == true, "\(arguments)")
        }
    }

    // MARK: - Folding

    @Test("Folding removes case, accents, points and quotes, and maps final letters")
    func folding() {
        let tokens = WordFolding.tokens(in: "Café, שָׁלוֹם! Dana's צה״ל ך")
        #expect(tokens.map(\.folded) == ["cafe", "שלומ", "danas", "צהל", "כ"])
        #expect(SessionSearch.queryWords("a Budget budget BUDGETS").map(\.text) == ["Budget", "BUDGETS"])
        #expect(SessionSearch.matches("ושהתקציב", "תקציב"))
        #expect(!SessionSearch.matches("וושהתקציב", "תקציב"), "at most three prefix letters")
    }
}
