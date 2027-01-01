import SwiftUI

/// One status row of the menu bar menu: plain text and an SF Symbol.
/// The text has no emoji, so VoiceOver reads only the words.
struct MenuStatusLine: Equatable {
    let title: String
    let symbol: String

    /// The status row for the pipeline state. `nil` for states whose menu
    /// section has no status row (idle, recording). `summary` is the one
    /// line for several running jobs ("Processing 3 meetings").
    static func forState(_ state: AppState, progress: Double?, summary: String? = nil) -> Self? {
        if let summary, state == .transcribing || state == .summarizing {
            return Self(title: summary, symbol: "square.stack.3d.up")
        }
        return switch state {
        case .idle, .recording:
            nil
        case .awaitingPostRecordingChoice:
            Self(title: "Recording saved — choose action", symbol: "pause.circle")
        case .transcribing:
            Self(
                title: progress.map { "Transcribing… \(Int($0 * 100))%" } ?? "Transcribing…",
                symbol: "waveform",
            )
        case .awaitingLongRecordingConfirmation:
            Self(title: "Long recording — confirm summarization", symbol: "pause.circle")
        case .summarizing:
            Self(title: "Summarizing…", symbol: "sparkles")
        case .done(_, let outcome):
            Self(
                title: outcome.title,
                symbol: outcome.isFailure ? "exclamationmark.circle" : "checkmark.circle",
            )
        case .error(let message):
            Self(title: message, symbol: "exclamationmark.triangle")
        }
    }

    var label: some View {
        Label(title, systemImage: symbol)
    }
}
