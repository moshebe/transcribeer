import Foundation
import TranscribeerSessions

/// What the History sidebar shows, made from the sessions, the filter, the
/// search and the tag rules.
struct HistorySidebarLists {
    /// People shown in the filter before "More…".
    static let peopleShown = 12

    var filtered: [Session] = []
    var groups: [SessionGroup] = []
    var allTags: [String] = []
    var people: [String] = []
    var morePeople: [String] = []
    /// The sidebar says "No meeting matches" when the search or the filter
    /// lists no rows. A search waits for its content scan first.
    var showsNoMatch = false

    /// What the lists depend on. `sessionsRevision` and `hitsRevision` change
    /// each time the sessions or the content hits are set.
    struct Input: Equatable {
        var sessionsRevision: Int
        var filter: HistoryFilter
        var query: String
        /// Query of the last finished content search.
        var searchedQuery: String
        var hitsRevision: Int
        var rules: TagRules
        /// Start of today: "Today" and "Yesterday" move at midnight.
        var today: Date
    }
}

/// Keeps the last `HistorySidebarLists`, so a redraw that changes none of the
/// inputs (a selection change, a status toast) does no list work. Held in
/// `@State` and not observed: filling it never starts a redraw.
final class HistorySidebarMemo {
    private var input: HistorySidebarLists.Input?
    private var lists = HistorySidebarLists()

    func lists(
        for input: HistorySidebarLists.Input,
        sessions: [Session],
        contentHits: [String: HistorySearchHit],
        now: Date = Date(),
    ) -> HistorySidebarLists {
        guard input != self.input else { return lists }
        let old = self.input
        let filter = input.filter
        var next = lists
        next.filtered = sessions.filter { session in
            filter.matches(session) && SessionSearch.matches(
                name: session.name,
                query: input.query,
                tags: session.tags,
                hasContentHit: contentHits[session.id] != nil,
            )
        }
        next.groups = SessionGrouper.group(next.filtered, now: now)
        next.showsNoMatch = !sessions.isEmpty && next.filtered.isEmpty
            && (HistorySearchFolding.normalizedQuery(input.query) != nil
                ? input.searchedQuery == input.query
                : filter.isActive)
        // Typing in the search field changes none of these.
        if old?.sessionsRevision != input.sessionsRevision || old?.rules != input.rules {
            next.allTags = TagCatalog.allTags(sessions: sessions.map(\.tags), rules: input.rules)
        }
        if old?.sessionsRevision != input.sessionsRevision || old?.filter != filter {
            let ranked = filter.peopleOptions(sessions, limit: .max)
            next.people = filter.peopleOptions(sessions, limit: HistorySidebarLists.peopleShown)
            next.morePeople = Array(ranked.dropFirst(HistorySidebarLists.peopleShown)).filter { !filter.hasPerson($0) }
        }
        self.input = input
        lists = next
        return next
    }
}
