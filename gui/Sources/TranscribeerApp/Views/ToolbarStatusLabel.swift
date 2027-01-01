import AppKit
import SwiftUI

/// Compact single-line state label for the History toolbar. Several running
/// jobs show one line ("Processing 3 meetings").
/// Moved out of `HistoryView` to keep that file under the length limit.
struct ToolbarStatusLabel: View {
    let runner: PipelineRunner
    @Environment(\.openWindow) private var openWindow

    /// A long status (an error) is cut here, so at a normal window width it
    /// does not push the toolbar buttons into the overflow menu. The full
    /// text is in the help tag.
    static let maxWidth: CGFloat = 240

    /// Only the prompt states are a button. The others are plain text, so
    /// the toolbar shows them without the glass frame of a button.
    static func showsButton(for state: AppState) -> Bool {
        switch state {
        case .awaitingPostRecordingChoice, .awaitingLongRecordingConfirmation: true
        default: false
        }
    }

    // The full `stateIndicator` with multi-line VStack is too tall for a
    // toolbar item — this surfaces just the essential status text.
    var body: some View {
        status
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: Self.maxWidth)
    }

    @ViewBuilder
    private var status: some View {
        switch runner.state {
        case .idle:
            EmptyView()
        case .recording(let startTime):
            TimelineView(.periodic(from: startTime, by: 1)) { context in
                let elapsed = Int(context.date.timeIntervalSince(startTime))
                Label(
                    "Recording  \(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))",
                    systemImage: "record.circle.fill",
                )
                .foregroundStyle(.red)
            }
        case .transcribing where runner.processingSummary != nil, .summarizing where runner.processingSummary != nil:
            Label(runner.processingSummary ?? "", systemImage: "square.stack.3d.up")
        case .transcribing:
            if let pct = runner.transcriptionProgress {
                Label("Transcribing  \(Int(pct * 100))%", systemImage: "waveform")
            } else {
                Label("Transcribing…", systemImage: "waveform")
            }
        case .summarizing:
            Label("Summarizing…", systemImage: "sparkles")
        case .done(_, let outcome):
            Label(
                outcome.title,
                systemImage: outcome.isFailure ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
            )
            .foregroundStyle(outcome.isFailure ? .orange : .green)
            .help(outcome.title)
        case .awaitingPostRecordingChoice, .awaitingLongRecordingConfirmation:
            // A button, not a label: the prompt window may be closed or hidden.
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: PendingPrompt.windowID)
            } label: {
                Label(PendingPrompt.buttonTitle(for: runner.state) ?? "", systemImage: "questionmark.circle")
            }
            .help("Open the prompt for the recording that just stopped")
        case .error(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .help(msg)
        }
    }
}
