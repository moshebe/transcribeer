import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

struct SessionTagsTests {
    // MARK: - Reading

    @Test("Python-era tags read as the user's tags")
    func pythonTagsAreUsers() {
        let tags = SessionTags(meta: ["tags": ["weekly"]])
        #expect(tags.tags == ["weekly"])
        #expect(tags.source(of: "weekly") == .user)
        #expect(tags.removed.isEmpty)
    }

    @Test("Sources, removed tags, spaces and case")
    func readsAllKeys() {
        let tags = SessionTags(meta: [
            "tags": [" 1:1 ", "Hiring", "hiring", "", 7],
            "tag_sources": ["1:1": "rule", "hiring": "user", "gone": "rule"],
            "removed_tags": ["Team sync", "team SYNC"],
        ])
        #expect(tags.tags == ["1:1", "Hiring"])
        #expect(tags.source(of: "1:1") == .rule)
        #expect(tags.source(of: "HIRING") == .user)
        #expect(tags.removed == ["Team sync"])
        #expect(tags.isRemoved("team sync"))
    }

    @Test("Bad values read as no tags", arguments: [
        ["tags": "weekly"],
        ["tags": ["a": 1], "tag_sources": "rule", "removed_tags": 3],
        [:],
    ] as [[String: Any]])
    func badValuesReadEmpty(meta: [String: Any]) {
        let tags = SessionTags(meta: meta)
        #expect(tags.isEmpty)
        #expect(tags.removed.isEmpty)
    }

    // MARK: - Changing

    @Test("A removed tag goes to removed_tags, and adding it again takes it out")
    func removeThenAdd() {
        var tags = SessionTags(meta: ["tags": ["1:1"], "tag_sources": ["1:1": "rule"]])
        tags.remove("1:1")
        #expect(tags.tags.isEmpty)
        #expect(tags.removed == ["1:1"])
        tags.add("1:1")
        #expect(tags.tags == ["1:1"])
        #expect(tags.source(of: "1:1") == .user)
        #expect(tags.removed.isEmpty)
    }

    @Test("Adding a tag the session has keeps one copy and its spelling")
    func addKeepsOneCopy() {
        var tags = SessionTags(meta: ["tags": ["Customer"]])
        tags.add("  customer ")
        tags.add("   ")
        #expect(tags.tags == ["Customer"])
    }

    @Test("clean() trims, joins white space and cuts long text")
    func cleanTag() {
        #expect(SessionTags.clean("  team \n  sync ") == "team sync")
        #expect(SessionTags.clean(" \t ") == nil)
        #expect(SessionTags.clean(String(repeating: "x", count: 100))?.count == SessionTags.maxLength)
    }

    @Test("Rules add tags, drop rule tags they no longer give, and never touch user or removed tags")
    func applyRules() {
        var tags = SessionTags(meta: [
            "tags": ["Interview", "hiring"],
            "tag_sources": ["Interview": "rule"],
            "removed_tags": ["Customer"],
        ])
        tags.applyRules(["1:1", "Customer"])
        #expect(tags.tags == ["hiring", "1:1"])
        #expect(tags.source(of: "1:1") == .rule)
        #expect(tags.source(of: "hiring") == .user)
        #expect(!tags.contains("Customer"))
    }

    @Test("A user tag stays when a rule gives the same tag, and stays the user's")
    func userTagWinsOverRule() {
        var tags = SessionTags(meta: ["tags": ["1:1"]])
        tags.applyRules(["1:1"])
        tags.applyRules([])
        #expect(tags.tags == ["1:1"])
        #expect(tags.source(of: "1:1") == .user)
    }

    // MARK: - Writing

    @Test("write() produces the three keys, and leaves out empty ones")
    func writesKeys() {
        var tags = SessionTags()
        tags.add("hiring")
        tags.applyRules(["1:1"])
        tags.remove("Team sync")
        var meta: [String: Any] = ["name": "x"]
        tags.write(into: &meta)
        #expect(meta["tags"] as? [String] == ["hiring", "1:1"])
        #expect(meta["tag_sources"] as? [String: String] == ["hiring": "user", "1:1": "rule"])
        #expect(meta["removed_tags"] as? [String] == ["Team sync"])

        SessionTags().write(into: &meta)
        #expect(meta["tags"] == nil && meta["tag_sources"] == nil && meta["removed_tags"] == nil)
        #expect(meta["name"] as? String == "x")
    }

    @Test("Round trip through meta.json keeps everything")
    func roundTrip() {
        var tags = SessionTags()
        tags.add("Directors")
        tags.applyRules(["1:1"])
        tags.remove("Customer")
        var meta: [String: Any] = [:]
        tags.write(into: &meta)
        #expect(SessionTags(meta: meta) == tags)
    }
}

// MARK: - Rules

struct TagRulesTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let input: TagRuleInput
        let expected: [String]
        let testDescription: String
    }

    static let cases: [Case] = [
        Case(
            input: .init(title: "Sync", otherParticipants: 1),
            expected: ["1:1", "Team sync"],
            testDescription: "one other seen",
        ),
        Case(
            input: .init(title: "Planning", otherParticipants: 2, otherAttendees: 1),
            expected: [],
            testDescription: "two seen wins over one invited",
        ),
        Case(
            input: .init(title: "Planning", otherAttendees: 1),
            expected: ["1:1"],
            testDescription: "nobody seen, one invited",
        ),
        Case(
            input: .init(title: "Planning", otherAttendees: 3),
            expected: [],
            testDescription: "nobody seen, three invited",
        ),
        Case(
            input: .init(title: "Interview: backend role"),
            expected: ["Interview"],
            testDescription: "word in the title",
        ),
        Case(
            input: .init(title: "Call", eventTitle: "Board meeting Q4"),
            expected: ["Directors"],
            testDescription: "word in the event title",
        ),
        Case(
            input: .init(title: "Dashboard review"),
            expected: [],
            testDescription: "a word inside another word does not count",
        ),
        Case(
            input: .init(title: "ראיון עם מועמדת"),
            expected: ["Interview"],
            testDescription: "Hebrew word",
        ),
        Case(
            input: .init(title: "שיחה ללקוח חדש"),
            expected: ["Customer"],
            testDescription: "Hebrew word with one prefix letter",
        ),
        Case(
            input: .init(title: "CUSTOMER call, daily"),
            expected: ["Customer", "Team sync"],
            testDescription: "case does not count, two word tags",
        ),
        Case(input: .init(title: ""), expected: [], testDescription: "empty title"),
    ]

    @Test("Rule table", arguments: cases)
    func ruleTable(_ item: Case) {
        #expect(TagRules().tags(for: item.input) == item.expected)
    }

    @Test("The user's word lists replace the defaults, and own tags get rules too")
    func customLists() {
        let rules = TagRules(words: ["Customer": ["acme"], "Offsite": ["offsite"]])
        #expect(rules.tags(for: .init(title: "Acme kickoff")) == ["Customer"])
        #expect(rules.tags(for: .init(title: "customer call")).isEmpty)
        #expect(rules.tags(for: .init(title: "Team offsite")) == ["Offsite"])
        #expect(rules.wordTags == ["Customer", "Offsite"])
    }

    static let start = "2026-01-01T10:00:00Z"
    static let end = "2026-01-01T10:10:00Z"

    @Test("Rule input from meta.json counts people without the user")
    func inputFromMeta() {
        let meta: [String: Any] = [
            "name": "Weekly",
            "participants": [
                ["name": "Me", "firstSeenAt": Self.start, "lastSeenAt": Self.end, "isMe": true],
                ["name": "Dana", "firstSeenAt": Self.start, "lastSeenAt": Self.end],
            ],
            "calendar_event": ["title": "Dana / Me", "attendees": [["name": "Dana"], ["name": "Sam"]]],
        ]
        let input = TagRuleInput(meta: meta)
        let expected = TagRuleInput(title: "Weekly", eventTitle: "Dana / Me", otherParticipants: 1, otherAttendees: 2)
        #expect(input == expected)
    }

    @Test("The rules file round-trips as JSON")
    func rulesJSON() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tag-rules-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TagRulesStore.load(from: url) == TagRules())
        let rules = TagRules(words: ["Customer": ["acme", "globex"]])
        #expect(TagRulesStore.save(rules, to: url))
        #expect(TagRulesStore.load(from: url) == rules)
        try Data("not json".utf8).write(to: url)
        #expect(TagRulesStore.load(from: url) == TagRules())
    }

    @Test("Typed word lists split at commas, without blanks or copies")
    func wordsFromText() {
        #expect(TagRulesStore.words(from: " acme, Globex ,, acme ,team  meeting") == ["acme", "Globex", "team meeting"])
    }
}
