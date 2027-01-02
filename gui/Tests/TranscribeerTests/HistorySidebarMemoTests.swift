import Foundation
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

struct HistorySidebarMemoTests {
    private static let now = Date(timeIntervalSince1970: 1_780_000_000)

    @Test func sameInputGivesTheKeptLists() {
        let memo = HistorySidebarMemo()
        let input = Self.input()
        let first = memo.lists(for: input, sessions: Self.sessions, contentHits: [:], now: Self.now)
        // Other sessions with the same revision: the memo does not look at them.
        let second = memo.lists(for: input, sessions: [], contentHits: [:], now: Self.now)
        #expect(first.filtered.count == 3)
        #expect(second.filtered.count == 3)
    }

    @Test func newSessionsRevisionMakesTheListsAgain() {
        let memo = HistorySidebarMemo()
        _ = memo.lists(for: Self.input(), sessions: Self.sessions, contentHits: [:], now: Self.now)
        let lists = memo.lists(for: Self.input(revision: 2), sessions: [], contentHits: [:], now: Self.now)
        #expect(lists.filtered.isEmpty)
        #expect(lists.people.isEmpty)
    }

    @Test func searchAndFilterNarrowTheRows() {
        let memo = HistorySidebarMemo()
        let searched = Self.lists(memo, Self.input(query: "budget"))
        #expect(searched.filtered.map(\.name) == ["Budget check"])
        #expect(searched.groups.flatMap(\.sessions).map(\.name) == ["Budget check"])

        var filter = HistoryFilter()
        filter.toggleTag("team")
        let filtered = Self.lists(memo, Self.input(filter: filter))
        #expect(filtered.filtered.map(\.name) == ["Plan review", "Weekly sync"])
        #expect(filtered.allTags.contains("team"))
        #expect(filtered.people.first?.label == "Person A")
    }

    @Test func contentHitListsTheRow() {
        let memo = HistorySidebarMemo()
        let snippet = HistorySearchSnippet(prefix: "", match: "zebra", suffix: "")
        let hit = HistorySearchHit(field: .transcript, snippet: snippet)
        let lists = memo.lists(
            for: Self.input(query: "zebra", hits: 1),
            sessions: Self.sessions,
            contentHits: ["/tmp/c": hit],
            now: Self.now,
        )
        #expect(lists.filtered.map(\.name) == ["Budget check"])
    }

    // MARK: - Fixtures

    private static func lists(_ memo: HistorySidebarMemo, _ input: HistorySidebarLists.Input) -> HistorySidebarLists {
        memo.lists(for: input, sessions: sessions, contentHits: [:], now: now)
    }

    private static func input(
        revision: Int = 1,
        filter: HistoryFilter = HistoryFilter(),
        query: String = "",
        hits: Int = 0,
    ) -> HistorySidebarLists.Input {
        .init(
            sessionsRevision: revision,
            filter: filter,
            query: query,
            searchedQuery: query,
            hitsRevision: hits,
            rules: TagRules(),
            book: PeopleBook(meetings: revision == 1 ? sessions.map(\.people) : []),
            today: now,
        )
    }

    private static let sessions: [Session] = [
        session("a", "Plan review", tags: ["team"], people: ["Person A", "Person B"], hoursAgo: 1),
        session("b", "Weekly sync", tags: ["team"], people: ["Person A"], hoursAgo: 30),
        session("c", "Budget check", tags: [], people: [], hoursAgo: 900),
    ]

    private static func session(_ id: String, _ name: String, tags: [String], people: [String], hoursAgo: Double)
        -> Session {
        var session = Session(
            id: "/tmp/\(id)",
            path: URL(fileURLWithPath: "/tmp/\(id)"),
            name: name,
            isUntitled: false,
            date: now.addingTimeInterval(-hoursAgo * 3600),
            formattedDate: "",
            duration: "",
            snippet: "",
            language: nil,
            detectedLanguage: nil,
            hasAudio: false,
            hasTranscript: false,
            hasSummary: false,
            startedAt: nil,
            endedAt: nil,
        )
        session.tags = tags
        session.people = people.map { PersonRef(name: $0) }
        return session
    }
}
