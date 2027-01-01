import Foundation

/// The monthly limit and the running usage record, at the start and the end
/// of each transcription and summary.
extension PipelineRunner {
    /// Before a run: ask when it is paid and the month is over the limit.
    /// Throws `UsageLimitError.skipped` when the user skips it. A local or
    /// subscription run returns at once.
    func checkUsageLimit(_ stage: UsageRecord.Stage, backend: String, config: AppConfig, session: URL) async throws {
        try await UsageLimitGate.shared.check(
            stage: stage,
            backend: backend,
            config: config,
            sessionName: SessionManager.displayName(session),
            isRecording: { [weak self] in self?.state.isRecording ?? false },
        )
    }

    /// `checkUsageLimit` for a transcription with the backend in `config`.
    func checkTranscriptionLimit(config: AppConfig, session: URL) async throws {
        let backend = config.transcriptionBackend
        try await checkUsageLimit(.transcription, backend: backend, config: config, session: session)
    }

    /// After a run is saved: add it to the running record, and tell the user
    /// when it moved the month over the limit.
    func recordUsage(_ usage: PipelineUsage, stage: UsageRecord.Stage, isNewMeeting: Bool, config: AppConfig) {
        UsageStore.record(usage, stage: stage, isNewMeeting: isNewMeeting)
        guard UsageBilling.of(stage: stage, backend: usage.backend) == .apiKey,
              config.usage.monthlyLimitEnabled
        else { return }
        Task { await UsageLimitGate.shared.runFinished(stage: stage, backend: usage.backend, config: config) }
    }
}
