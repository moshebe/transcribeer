import SwiftUI

/// "Restore Previous" next to Regenerate / Re-transcribe. Swaps the current
/// transcript or summary with the version from before the last successful
/// run, so a second click undoes the first. Hidden when there is no previous
/// version or a run of the stage is active.
struct RestorePreviousButton: View {
    let stage: PipelineStage
    let isVisible: Bool
    let onRestore: (PipelineStage) -> Void

    var body: some View {
        if isVisible {
            Button {
                onRestore(stage)
            } label: {
                Label("Restore Previous", systemImage: "arrow.uturn.backward")
            }
            .controlSize(.small)
            .help(stage == .transcription
                  ? "Swap in the transcript from before the last re-transcribe"
                  : "Swap in the summary from before the last regenerate")
        }
    }
}
