import AppKit

/// Labels and the confirm step for cancelling a transcription or summary.
/// "Stop" is for a recording only: stopping a recording keeps it, while
/// cancelling processing discards the work done so far.
enum ProcessingCancel {
    /// From this transcription progress on, a cancel asks first.
    static let confirmProgressThreshold = 0.2

    static func title(for state: AppState) -> String? {
        switch state {
        case .transcribing: "Cancel Transcription"
        case .summarizing: "Cancel Summary"
        default: nil
        }
    }

    /// A transcription that has done a large part of its work asks first.
    /// A summary has no progress value and is quick to run again, so it does not ask.
    static func needsConfirmation(state: AppState, progress: Double?) -> Bool {
        guard case .transcribing = state, let progress else { return false }
        return progress >= confirmProgressThreshold
    }

    /// Cancel the running job. Ask first when `needsConfirmation` says so.
    @MainActor
    static func cancel(_ runner: PipelineRunner) {
        if needsConfirmation(state: runner.state, progress: runner.transcriptionProgress) {
            guard confirm(progress: runner.transcriptionProgress ?? 0) else { return }
        }
        runner.cancelProcessing()
    }

    /// Cancel the running job of `session` only. Other jobs keep running.
    @MainActor
    static func cancel(_ runner: PipelineRunner, session: URL) {
        guard let job = runner.runningJob(for: session) else { return }
        cancel(job, runner: runner)
    }

    /// Cancel `job` only. Ask first when `needsConfirmation` says so.
    @MainActor
    static func cancel(_ job: ProcessingJob, runner: PipelineRunner) {
        let progress = job.transcription.progress
        if needsConfirmation(state: job.appState, progress: progress) {
            let name = SessionManager.displayName(job.session)
            guard confirm(progress: progress ?? 0, name: name) else { return }
        }
        runner.cancel(job)
    }

    @MainActor
    private static func confirm(progress: Double, name: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = name.map { "Cancel the transcription of “\($0)”?" } ?? "Cancel the transcription?"
        alert.informativeText = "It is \(Int(progress * 100))% done. The work done so far is lost. "
            + "The recording stays, and you can transcribe it again later."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue Transcribing")
        let cancelButton = alert.addButton(withTitle: "Cancel Transcription")
        cancelButton.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
