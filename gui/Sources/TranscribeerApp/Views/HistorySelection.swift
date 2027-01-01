import Foundation

/// Which session the History window selects by itself.
enum HistorySelection {
    /// The session to select after a pipeline state change, or `nil` to leave
    /// the selection alone. Only the start of a recording selects one: jobs
    /// change the state often, and that must not take the user away from the
    /// queue or from the session they read.
    static func afterStateChange(from old: AppState, to new: AppState, currentSession: URL?) -> String? {
        !old.isRecording && new.isRecording ? currentSession?.path : nil
    }

    /// The recording the main window shows as the recording page.
    struct RecordingPage: Equatable {
        let session: URL
        let startedAt: Date
    }

    /// The recording page for the selected session, or nil when it does not
    /// record now.
    static func recordingPage(
        _ state: AppState,
        session currentSession: URL?,
        selected selectedID: String?,
    ) -> RecordingPage? {
        guard case let .recording(startedAt) = state,
              let currentSession,
              selectedID == currentSession.path
        else { return nil }
        return RecordingPage(session: currentSession, startedAt: startedAt)
    }
}
