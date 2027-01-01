import SwiftUI

/// The main toolbar button of the History window: Record, Stop, Cancel, or
/// Show Queue while several meetings process.
struct RecordToolbarButton: View {
    let runner: PipelineRunner
    let config: AppConfig
    let onShowQueue: () -> Void

    /// Several jobs run: the toolbar shows one line and links to the queue.
    private var runsSeveral: Bool { runner.processingSummary != nil }

    var body: some View {
        switch runner.state {
        case .idle, .done, .error:
            Button {
                runner.startRecording(config: config)
            } label: {
                Label("Record", systemImage: "record.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .keyboardShortcut("r", modifiers: .command)
            .help("Start recording (⌘R)")
        case .recording:
            Button {
                runner.stopRecording()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop recording (⌘.)")
        case .transcribing where runsSeveral, .summarizing where runsSeveral:
            Button(action: onShowQueue) {
                Label("Show Queue", systemImage: "list.bullet.rectangle")
            }
            .help("Several meetings are processing. Stop one in the queue.")
        case .transcribing, .summarizing:
            let title = ProcessingCancel.title(for: runner.state) ?? "Cancel"
            Button {
                ProcessingCancel.cancel(runner)
            } label: {
                Label(title, systemImage: "xmark.circle")
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(".", modifiers: .command)
            .help("\(title) (⌘.)")
        case .awaitingPostRecordingChoice, .awaitingLongRecordingConfirmation:
            EmptyView()
        }
    }
}
