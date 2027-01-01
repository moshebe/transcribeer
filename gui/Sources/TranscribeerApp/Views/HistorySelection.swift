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
}
