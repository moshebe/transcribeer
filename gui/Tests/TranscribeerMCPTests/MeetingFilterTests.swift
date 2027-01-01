import Foundation
import Testing
@testable import TranscribeerMCP
import TranscribeerSessions

/// `people` and `tags`: filters of `list_meetings` and `search_meetings`,
/// and fields of their results.
struct MeetingFilterTests {
    let harness = ServerHarness(root: PinnedSessions.folder)

    private func listedIDs(_ arguments: [String: Any]) throws -> [String] {
        let json = try harness.toolJSON("list_meetings", arguments)
        return (json["meetings"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    private func meeting(_ id: String) throws -> [String: Any] {
        let json = try harness.toolJSON("list_meetings", ["limit": 100])
        return try #require((json["meetings"] as? [[String: Any]])?.first { $0["id"] as? String == id })
    }

    // MARK: - Filters

    @Test(
        "people: every entry must match part of a name, without case and accents",
        arguments: [
            (["dana"], ["v0.3-two-source"]),
            (["DÁNA lev"], ["v0.3-two-source"]),
            // Seen in one session, invited (renamed by the user) in the other.
            (["noa"], ["v0.4-tags", "v0.4-calendar-choice"]),
            (["noa", "alex"], ["v0.4-tags"]),
            // Added by the user; a guest known only by email.
            (["omer"], ["v0.4-calendar-choice"]),
            (["guest@example.org"], ["v0.4-calendar-choice"]),
            // Removed by the user.
            (["lior"], []),
            (["dana", "noa"], []),
        ] as [([String], [String])],
    )
    func peopleFilter(people: [String], expected: [String]) throws {
        #expect(try listedIDs(["people": people]) == expected)
    }

    @Test(
        "tags: every entry must be a tag, without case and spaces at the ends",
        arguments: [
            (["1:1"], ["v0.4-tags"]),
            ([" HIRING "], ["v0.4-tags"]),
            (["weekly"], ["v0.1-python"]),
            (["1:1", "hiring"], ["v0.4-tags"]),
            (["1:1", "weekly"], []),
            // A removed tag is not a tag.
            (["Team sync"], []),
            (["hir"], []),
        ] as [([String], [String])],
    )
    func tagsFilter(tags: [String], expected: [String]) throws {
        #expect(try listedIDs(["tags": tags]) == expected)
    }

    @Test("people and tags together, and with query")
    func combinedFilters() throws {
        #expect(try listedIDs(["people": ["noa"], "tags": ["1:1"]]) == ["v0.4-tags"])
        #expect(try listedIDs(["people": ["noa"], "query": "launch"]) == ["v0.4-calendar-choice"])
        let json = try harness.toolJSON("list_meetings", ["people": ["noa"], "limit": 1])
        #expect(json["total"] as? Int == 2)
        #expect(json["nextCursor"] is String)
    }

    @Test("Empty arrays and null filter nothing")
    func emptyFilters() throws {
        let all = try listedIDs([:])
        #expect(try listedIDs(["people": [String](), "tags": [String]()]) == all)
        #expect(try listedIDs(["people": NSNull(), "tags": NSNull()]) == all)
    }

    @Test(
        "Bad people or tags values are tool errors",
        arguments: [
            ["people": "dana"],
            ["people": [""]],
            ["people": ["  "]],
            ["tags": [1]],
            ["tags": Array(repeating: "x", count: 11)],
        ] as [[String: Any]],
    )
    func badFilters(arguments: [String: Any]) throws {
        for tool in ["list_meetings", "search_meetings"] {
            var arguments = arguments
            if tool == "search_meetings" { arguments["query"] = "budget" }
            let result = try harness.callTool(tool, arguments)
            #expect(result["isError"] as? Bool == true, "\(tool)")
            #expect(ServerHarness.text(of: result)?.contains("must be an array") == true)
        }
    }

    // MARK: - Results

    @Test("people says seen, invited or added; the user has me; a seen and invited person shows once")
    func peopleInResults() throws {
        let budget = try meeting("v0.3-two-source")
        let people = try #require(budget["people"] as? [[String: Any]])
        #expect(people.map { $0["name"] as? String } == ["Dana Levi", "Alex Kim", "sam@example.com"])
        #expect(people.map { $0["from"] as? String } == ["seen", "seen", "invited"])
        #expect(people.map { $0["me"] as? Bool } == [nil, true, nil])
        #expect((budget["tags"] as? [String])?.isEmpty == true)
    }

    @Test("Invited people come with the user's edits; an email only when the guest has no name")
    func invitedWithEdits() throws {
        let launch = try meeting("v0.4-calendar-choice")
        let people = try #require(launch["people"] as? [[String: Any]])
        #expect(people.map { $0["name"] as? String } == ["Noa B.", "guest@example.org", "Omer Tal"])
        #expect(people.map { $0["from"] as? String } == ["invited", "invited", "added"])
        let names = people.compactMap { $0["name"] as? String }
        #expect(!names.contains("noa@example.com"))
    }

    @Test("tags come in the order they were added; Python-era tags too")
    func tagsInResults() throws {
        #expect(try meeting("v0.4-tags")["tags"] as? [String] == ["1:1", "hiring"])
        #expect(try meeting("v0.1-python")["tags"] as? [String] == ["weekly"])
    }

    @Test("search_meetings filters by people and tags in every match mode and returns both")
    func searchFilters() throws {
        for match in ["phrase", "all", "any"] {
            let hit = try harness.toolJSON(
                "search_meetings",
                ["query": "budget", "match": match, "people": ["dana"]],
            )
            let meetings = try #require(hit["meetings"] as? [[String: Any]])
            #expect(meetings.map { $0["id"] as? String } == ["v0.3-two-source"], "\(match)")
            #expect((meetings.first?["people"] as? [[String: Any]])?.count == 3)
            #expect((meetings.first?["tags"] as? [String])?.isEmpty == true)

            let none = try harness.toolJSON("search_meetings", ["query": "budget", "match": match, "tags": ["1:1"]])
            #expect(none["total_meetings"] as? Int == 0, "\(match)")
        }
    }
}
