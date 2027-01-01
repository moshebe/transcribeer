import Foundation

/// Says where a session's transcript and summary were made, from the usage
/// records in `meta.json`.
enum SessionProvenance {
    /// For example "Transcribed on this Mac · Summarized with Claude (cloud)".
    /// `nil` when nothing was recorded, as in old sessions.
    static func line(transcription: PipelineUsage?, summary: PipelineUsage?) -> String? {
        let parts = [
            transcription.map { "Transcribed \(place(transcriptionBackend: $0.backend))" },
            summary.map { "Summarized \(place(summaryBackend: $0.backend))" },
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func place(transcriptionBackend raw: String) -> String {
        switch TranscriptionBackend(rawValue: raw) {
        case .whisperkit, .tinyasr, .speechAnalyzer: "on this Mac"
        case .openai: "with OpenAI (cloud)"
        case .gemini, .geminiSubscription: "with Gemini (cloud)"
        case nil: "with \(raw)"
        }
    }

    static func place(summaryBackend raw: String) -> String {
        switch LLMBackend(rawValue: raw) {
        // The Ollama host can be another computer, so do not say "on this Mac".
        case .ollama: "with Ollama"
        case .openai: "with OpenAI (cloud)"
        case .anthropic, .claudeSubscription: "with Claude (cloud)"
        case .codexSubscription: "with ChatGPT (cloud)"
        case .cursorSubscription: "with Cursor (cloud)"
        case .gemini: "with Gemini (cloud)"
        case nil: "with \(raw)"
        }
    }
}
