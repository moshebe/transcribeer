import SwiftUI

/// The main toolbar button of the History window: Record or Stop. While a
/// meeting processes, Cancel (or Show Queue for several) is next to Record:
/// the next meeting can start before the last one is ready.
struct RecordToolbarButton: View {
    let runner: PipelineRunner
    let config: AppConfig
    let onShowQueue: () -> Void

    /// Several jobs run: the toolbar shows one line and links to the queue.
    private var runsSeveral: Bool { runner.processingSummary != nil }

    var body: some View {
        switch runner.state {
        case .idle, .done, .error:
            recordButton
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
            recordButton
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
            recordButton
        case .awaitingPostRecordingChoice, .awaitingLongRecordingConfirmation:
            EmptyView()
        }
    }
    private var recordButton: some View {
        Button {
            runner.startRecording(config: config)
        } label: {
            Label("Record", systemImage: "record.circle.fill")
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .keyboardShortcut("r", modifiers: .command)
        .help("Start recording (⌘R)")
    }
}
