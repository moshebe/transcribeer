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
        case .ollama: "Ollama"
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
        case .outline: "Making the outline with \(summaryPlace(summary))"
        case .speakers: "Fixing speakers on this Mac"
        case .separation: "Separating speakers on this Mac"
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
        case .outline: lane == .local ? "Outline on this Mac." : "Outline."
        case .speakers: "Fix Speakers on this Mac."
        case .separation: "Speaker separation on this Mac."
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

    /// Header line for the services set in Settings: "At once: up to 2
    /// transcriptions with OpenAI and 3 summaries with Claude."
    static func limitsLine(
        _ limits: ConcurrencyLimits,
        transcription: TranscriptionBackend,
        summary: LLMBackend,
    ) -> String {
        let lanes = (ProcessingLane.transcription(transcription), ProcessingLane.summary(summary))
        if lanes == (.local, .local) { return "This Mac runs one job at a time." }
        let transcriptions = limits.limit(for: lanes.0)
        let summaries = limits.limit(for: lanes.1)
        return "At once: up to \(transcriptions) \(transcriptions == 1 ? "transcription" : "transcriptions") "
            + "with \(transcriptionPlace(transcription)) "
            + "and \(summaries) \(summaries == 1 ? "summary" : "summaries") with \(summaryPlace(summary))."
    }

    /// "Summarization failed: <message>".
    static func failure(_ failure: SessionFailure) -> String {
        "\(failure.title): \(failure.message)"
    }
}
