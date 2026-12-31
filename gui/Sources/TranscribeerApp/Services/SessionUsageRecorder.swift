import Foundation

/// Builds the `PipelineUsage` records for a session's
/// transcription and summarization. Extracted from `PipelineRunner` so the
/// runner stays under SwiftLint's type-body-length cap. The runner commits
/// the records together with the result files.
@MainActor
enum SessionUsageRecorder {
    /// The `transcription_meta` record of a run. Audio duration is rederived
    /// from the session's recorded file so the same call works for both live
    /// and re-transcribe paths. The caller commits it with the transcript.
    static func transcriptionUsage(
        session: URL,
        config: AppConfig,
        duration: TimeInterval,
    ) -> PipelineUsage {
        let backend = config.transcriptionBackend
        let model = transcriptionModel(for: backend, config: config)
        let audioSeconds = SessionManager.audioDurationSeconds(in: session)
        let cost = PricingCatalog.transcriptionCost(
            backend: backend,
            model: model,
            audioSeconds: audioSeconds,
        )
        return PipelineUsage(
            backend: backend,
            model: model,
            inputTokens: nil,
            outputTokens: nil,
            audioSeconds: audioSeconds,
            costUSD: cost,
            durationSeconds: duration,
            completedAt: Date(),
        )
    }

    /// The `summarization_meta` record of a run, from the token counts
    /// returned by the LLM and the backend/model in `config`. The caller
    /// commits it with the summary.
    static func summarizationUsage(
        config: AppConfig,
        usage: TokenUsage?,
        duration: TimeInterval,
    ) -> PipelineUsage {
        let cost = PricingCatalog.summarizationCost(
            backend: config.llmBackend,
            model: config.llmModel,
            inputTokens: usage?.inputTokens,
            outputTokens: usage?.outputTokens,
        )
        return PipelineUsage(
            backend: config.llmBackend,
            model: config.llmModel,
            inputTokens: usage?.inputTokens,
            outputTokens: usage?.outputTokens,
            audioSeconds: nil,
            costUSD: cost,
            durationSeconds: duration,
            completedAt: Date(),
        )
    }

    /// Resolve the model id reported in `transcription_meta` for a given
    /// backend, pulling from whichever per-backend config field holds it.
    private static func transcriptionModel(for backend: String, config: AppConfig) -> String {
        switch TranscriptionBackend.from(backend) {
        case .whisperkit: config.whisperModel
        case .tinyasr: "tinyasr"
        case .speechAnalyzer: "apple-speech-analyzer"
        case .openai: config.openaiTranscriptionModel
        case .gemini: config.geminiTranscriptionModel
        case .geminiSubscription: config.geminiSubscriptionModel
        }
    }
}
