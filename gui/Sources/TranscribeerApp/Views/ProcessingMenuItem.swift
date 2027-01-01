import SwiftUI

/// The menu bar item under a processing status line: Cancel for one job,
/// or a way to the queue when several run (each is stopped there).
struct ProcessingMenuItem: View {
    let runner: PipelineRunner
    let showQueue: () -> Void

    var body: some View {
        if runner.processingSummary != nil {
            Button("Show Queue…", action: showQueue)
        } else {
            Button(ProcessingCancel.title(for: runner.state) ?? "Cancel") {
                ProcessingCancel.cancel(runner)
            }
        }
    }
}
