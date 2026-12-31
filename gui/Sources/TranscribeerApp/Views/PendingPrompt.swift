/// A pipeline prompt that waits for the user (the "Recording Action" window).
enum PendingPrompt {
    /// Window id of the scene that shows the prompt.
    static let windowID = "pipeline-sheet"

    /// Toolbar button title for a state that waits for the user, else `nil`.
    static func buttonTitle(for state: AppState) -> String? {
        switch state {
        case .awaitingPostRecordingChoice: "Choose Action…"
        case .awaitingLongRecordingConfirmation: "Confirm Summary…"
        default: nil
        }
    }
}
