import Foundation

/// Words of the Queue screen: what a job does, where, and why it waits.
/// Pure, so the wording is tested without a window.
enum QueueText {
    static func transcriptionPlace(_ backend: TranscriptionBackend) -> String {
        switch backend {
        case .whisperkit: "WhisperKit on this Mac"
        case .tinyasr: "TinyASR on this Mac"
        case .speechAnalyzer: "Apple Speech on this Mac"
        case .openai: "OpenAI"
        case .gemini: "Gemini"
        case .geminiSubscription: "your Gemini plan"
        }
    }

    static func summaryPlace(_ backend: LLMBackend) -> String {
        switch backend {
        case .ollama: "Ollama on this Mac"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Gemini"
        case .claudeSubscription: "Claude"
        case .codexSubscription: "Codex"
        case .cursorSubscription: "Cursor"
        }
    }

    /// "Transcribing with OpenAI", "Summarizing with Claude".
    static func running(
        stage: ProcessingJob.Stage,
        transcription: TranscriptionBackend,
        summary: LLMBackend,
    ) -> String {
        switch stage {
        case .transcription: "Transcribing with \(transcriptionPlace(transcription))"
        case .summary: "Summarizing with \(summaryPlace(summary))"
        }
    }

    /// "Transcription. Starts when a place is free."
    static func waiting(
        stage: ProcessingJob.Stage,
        lane: ProcessingLane,
        reason: LaneScheduler.BlockReason?,
    ) -> String {
        let what = switch stage {
        case .transcription: lane == .local ? "Transcription on this Mac." : "Transcription."
        case .summary: lane == .local ? "Summary on this Mac." : "Summary."
        }
        let why = switch reason {
        case .recording: "Starts when the recording ends."
        case .sessionBusy: stage == .summary
            ? "Starts when its transcript is ready."
            : "Starts when the other job for this meeting ends."
        case .laneFull: "Starts when a place is free."
        case nil: "Starting…"
        }
        return "\(what) \(why)"
    }

    /// Header line: "Runs up to 2 transcriptions and 3 summaries at once."
    /// Uses the API limits, the common case.
    static func limitsLine(_ limits: ConcurrencyLimits) -> String {
        let safe = limits.clamped
        let transcriptions = safe.apiTranscriptions == 1
            ? "1 transcription"
            : "\(safe.apiTranscriptions) transcriptions"
        let summaries = safe.apiSummaries == 1 ? "1 summary" : "\(safe.apiSummaries) summaries"
        return "Runs up to \(transcriptions) and \(summaries) at once."
    }

    /// "Summarization failed: <message>".
    static func failure(_ failure: SessionFailure) -> String {
        "\(failure.title): \(failure.message)"
    }
}
