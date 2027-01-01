import Foundation
import Observation

/// What the app does when the user acts on a finished session: from the
/// menu bar, from the "done" notification, or from a
/// notification button. All entry points build one of these, so they stay
/// consistent.
enum CompletionAction: Equatable {
    /// Open the History window with this session selected.
    case openInHistory(sessionPath: String)
    /// Reveal the session folder in Finder.
    case showInFinder(sessionPath: String)

    /// The main action. The user wants to read the result.
    static func primary(sessionPath: String) -> Self {
        .openInHistory(sessionPath: sessionPath)
    }

    /// The secondary action.
    static func secondary(sessionPath: String) -> Self {
        .showInFinder(sessionPath: sessionPath)
    }
}

/// One-shot request to select a session in the History window.
///
/// The window may not exist yet when the request is made, so the request
/// waits here until `HistoryView` takes it.
@Observable @MainActor
final class HistoryFocus {
    private(set) var pendingSessionPath: String?

    func request(sessionPath: String) {
        pendingSessionPath = sessionPath
    }

    /// Returns the waiting request, if any, and clears it.
    func take() -> String? {
        defer { pendingSessionPath = nil }
        return pendingSessionPath
    }
}

// MARK: - Performing

extension CompletionAction {
    /// Run the action. The side effects are parameters, so tests can check
    /// what each action triggers without a window or Finder.
    @MainActor
    func perform(
        focus: HistoryFocus,
        openHistoryWindow: () -> Void,
        reveal: (URL) -> Void
    ) {
        switch self {
        case .openInHistory(let sessionPath):
            // Set the request first. A History window that already exists
            // sees it at once. A new window takes it when it appears.
            focus.request(sessionPath: sessionPath)
            openHistoryWindow()
        case .showInFinder(let sessionPath):
            reveal(URL(fileURLWithPath: sessionPath))
        }
    }
}

// MARK: - Search filter

/// The History sidebar search, as pure functions.
enum SessionSearch {
    /// A row is listed when the query is empty, the title or a tag matches,
    /// or the session content matched (`hasContentHit`). The title rule is
    /// the History search rule: ignores case and diacritics. A tag match
    /// lets the user search by type of meeting ("interview").
    static func matches(name: String, query: String, tags: [String] = [], hasContentHit: Bool = false) -> Bool {
        HistorySearchFolding.normalizedQuery(query) == nil
            || hasContentHit
            || HistorySearchService.matchesTitle(name, query: query)
            || tags.contains { HistorySearchService.matchesTitle($0, query: query) }
    }

    /// The search text to use when the app jumps to the session called `name`.
    /// An active filter that hides the session is cleared. Otherwise it stays.
    static func searchText(
        _ current: String,
        keepingVisible name: String,
        hasContentHit: Bool = false,
    ) -> String {
        matches(name: name, query: current, hasContentHit: hasContentHit) ? current : ""
    }

    /// The sidebar says "no results" when a query lists no rows. It waits
    /// until the content search for this query has finished
    /// (`searchedQuery == query`), so the state does not flash while typing.
    static func showsNoResults(query: String, visibleCount: Int, searchedQuery: String) -> Bool {
        HistorySearchFolding.normalizedQuery(query) != nil
            && visibleCount == 0
            && searchedQuery == query
    }
}

// MARK: - Early delivery

/// Holds values that arrive before a handler exists, and hands them over
/// when it is installed. A notification click can reach the app delegate
/// before the SwiftUI scene sets its callback.
final class PendingDelivery<Value> {
    private let lock = NSLock()
    private var pending: [Value] = []
    private var handler: ((Value) -> Void)?

    /// Deliver now if a handler exists. Otherwise keep the value.
    func deliver(_ value: Value) {
        lock.lock()
        guard let handler else {
            pending.append(value)
            lock.unlock()
            return
        }
        lock.unlock()
        handler(value)
    }

    /// Install the handler and deliver everything that waited, in order.
    func setHandler(_ newHandler: @escaping (Value) -> Void) {
        lock.lock()
        handler = newHandler
        let waiting = pending
        pending = []
        lock.unlock()
        waiting.forEach(newHandler)
    }
}
