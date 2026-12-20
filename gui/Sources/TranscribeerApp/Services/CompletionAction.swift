import Foundation
import Observation

/// What the app does when the user acts on a finished session: from the
/// menu bar, from the "Transcription complete" notification, or from a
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
