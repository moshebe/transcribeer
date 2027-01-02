import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

struct HistoryFilterTests {
    static func session(
        _ id: String,
        tags: [String] = [],
        people: [String] = [],
        summary: Bool = false,
        failed: Bool = false,
    ) -> Session {
        Session(
            id: id,
            path: URL(fileURLWithPath: "/tmp/\(id)"),
            name: id,
            isUntitled: false,
            date: Date(timeIntervalSince1970: 0),
            formattedDate: "",
            duration: "",
            snippet: "",
            language: nil,
            detectedLanguage: nil,
            hasAudio: true,
            hasTranscript: summary,
            hasSummary: summary,
            startedAt: nil,
            endedAt: nil,
            lastFailure: failed ? SessionFailure(stage: .summarization, message: "x") : nil,
            tags: tags,
            people: people.map { PersonRef(name: $0) },
        )
    }

    static let sessions = [
        session("a", tags: ["1:1"], people: ["Dana"], summary: true),
        session("b", tags: ["Interview"], people: ["Sam", "Dana"]),
        session("c", tags: ["Team sync", "Customer"], people: ["Yossi"], failed: true),
        session("d"),
    ]

    static let book = PeopleBook(meetings: sessions.map(\.people))

    static func visible(_ filter: HistoryFilter) -> [String] {
        sessions.filter { filter.matches($0, book: book) }.map(\.id)
    }

    @Test("No filter lists every session")
    func emptyFilter() {
        let filter = HistoryFilter()
        #expect(!filter.isActive)
        #expect(Self.visible(filter) == ["a", "b", "c", "d"])
    }

    @Test("Several values of one kind: any of them")
    func valuesOfOneKind() {
        var filter = HistoryFilter()
        filter.toggleTag("1:1")
        filter.toggleTag("customer")
        #expect(Self.visible(filter) == ["a", "c"])
        #expect(filter.count == 2)
    }

    @Test("Kinds combine: every kind must fit")
    func kindsCombine() {
        var filter = HistoryFilter()
        filter.togglePerson("name:dana")
        #expect(Self.visible(filter) == ["a", "b"])
        filter.toggleStatus(.notComplete)
        #expect(Self.visible(filter) == ["b"])
        filter.toggleTag("Interview")
        #expect(Self.visible(filter) == ["b"])
        filter.toggleTag("Interview")
        filter.toggleTag("1:1")
        #expect(Self.visible(filter).isEmpty)
    }

    @Test("Toggle twice turns a value off; clear() turns all off")
    func toggleAndClear() {
        var filter = HistoryFilter()
        filter.toggleStatus(.failed)
        #expect(filter.hasStatus(.failed))
        filter.toggleStatus(.failed)
        #expect(!filter.isActive)
        filter.toggleTag("x")
        filter.togglePerson("y")
        filter.clear()
        #expect(filter == HistoryFilter())
    }

    @Test("Status values never overlap", arguments: [
        (session("s", summary: true), SessionStatus.complete),
        (session("s"), SessionStatus.notComplete),
        (session("s", summary: true, failed: true), SessionStatus.failed),
    ])
    func status(session: Session, expected: SessionStatus) {
        #expect(SessionStatus.of(session) == expected)
    }

    @Test("People: most frequent first, the rest by name, picked people stay")
    func peopleOptions() {
        func names(_ filter: HistoryFilter, _ limit: Int) -> [[String]] {
            let options = filter.peopleOptions(Self.book, limit: limit)
            return [options.shown.map(\.label), options.more.map(\.label)]
        }
        var filter = HistoryFilter()
        #expect(names(filter, 10) == [["Dana", "Sam", "Yossi"], []])
        #expect(names(filter, 1) == [["Dana"], ["Sam", "Yossi"]])
        filter.togglePerson("name:yossi")
        #expect(names(filter, 1) == [["Dana", "Yossi"], ["Sam"]])
    }

    @Test("A picked person stays picked after a join")
    func followsJoin() throws {
        var filter = HistoryFilter()
        filter.togglePerson("name:sam")
        var choices = PeopleChoices()
        let sam = try #require(Self.book.person(key: "name:sam"))
        try choices.join(sam, into: #require(Self.book.person(key: "name:yossi")))
        let joined = PeopleBook(meetings: Self.sessions.map(\.people), choices: choices)
        filter.follow(joined)
        #expect(filter.hasPerson("name:yossi"))
        #expect(Self.sessions.filter { filter.matches($0, book: joined) }.map(\.id) == ["b", "c"])
    }

    @Test("Search finds a session by its tag")
    func searchByTag() {
        #expect(SessionSearch.matches(name: "Weekly", query: "interv", tags: ["Interview"]))
        #expect(!SessionSearch.matches(name: "Weekly", query: "interv", tags: ["Customer"]))
        #expect(SessionSearch.matches(name: "Weekly", query: "", tags: []))
    }

    @Test("Tag catalog: built-in tags, then the tags in use by name, each once")
    func catalog() {
        let all = TagCatalog.allTags(sessions: [["zeta", "1:1"], ["Alpha", "ZETA"]])
        #expect(all == SessionTags.builtIn + ["Alpha", "zeta"])
    }

    @Test("Tag coverage over several sessions")
    func coverage() {
        #expect(TagCoverage.of("a", in: [["A"], ["a", "b"]]) == .all)
        #expect(TagCoverage.of("b", in: [["A"], ["a", "b"]]) == .some)
        #expect(TagCoverage.of("c", in: [["A"], ["a", "b"]]) == .none)
    }
}

// MARK: - Session people

struct SessionPeopleTests {
    @Test("People: participants without the user, then invitees by name or email, each once")
    func peopleFromMeta() {
        let start = "2026-01-01T10:00:00Z"
        let end = "2026-01-01T10:10:00Z"
        let meta: [String: Any] = [
            "participants": [
                ["name": "Me", "firstSeenAt": start, "lastSeenAt": end, "isMe": true],
                ["name": "Dana Levi", "firstSeenAt": start, "lastSeenAt": end],
            ],
            "calendar_event": [
                "attendees": [
                    ["name": "dana levi", "email": "dana@example.com"],
                    ["email": "sam@example.com"],
                    ["name": "  "],
                ],
            ],
        ]
        #expect(SessionFiles.people(from: meta) == ["Dana Levi", "sam@example.com"])
        #expect(SessionFiles.people(from: [:]).isEmpty)
    }
}
