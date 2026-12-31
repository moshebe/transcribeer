/// Supported transcription backends.
///
/// `whisperkit` runs WhisperKit locally on the Apple Neural Engine.
/// `tinyasr` runs the tinyasr library locally on the CPU. Its models are small
/// (about 35 MB for each language group) and fast; it has no diarization.
/// `speechAnalyzer` runs Apple's SpeechAnalyzer / SpeechTranscriber (macOS 26+)
/// fully on-device. Faster and more accurate than WhisperKit for the
/// locales it supports, but does not include Hebrew.
/// `openai` and `gemini` call cloud APIs that take an audio file and return
/// segmented text. They reuse `KeychainHelper` for API keys (same slot as
/// summarization for `openai`, dedicated slot for `gemini`).
/// `geminiSubscription` sends the audio to Gemini through the Antigravity CLI
/// (`agy`), signed in with the user's Google account: no API key, no cost for
/// each request (see `AntigravityCLI`).
enum TranscriptionBackend: String, CaseIterable, Identifiable, Sendable {
    case whisperkit
    case tinyasr
    case speechAnalyzer = "speech_analyzer"
    case openai
    case gemini
    case geminiSubscription = "gemini_subscription"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whisperkit: "Local (WhisperKit)"
        case .tinyasr: "Local (TinyASR)"
        case .speechAnalyzer: "Apple SpeechAnalyzer (macOS 26+)"
        case .openai: "OpenAI"
        case .gemini: "Gemini"
        case .geminiSubscription: "Gemini (Google subscription)"
        }
    }

    /// Whether this backend authenticates with an API key stored in the
    /// Keychain (or read from an environment variable as a fallback).
    var usesAPIKey: Bool {
        switch self {
        case .whisperkit, .tinyasr, .speechAnalyzer, .geminiSubscription: false
        case .openai, .gemini: true
        }
    }

    /// Whether this backend runs fully on-device (no network required).
    var isLocal: Bool {
        switch self {
        case .whisperkit, .tinyasr, .speechAnalyzer: true
        case .openai, .gemini, .geminiSubscription: false
        }
    }

    /// Whether this backend sends audio to a cloud model (an API or a
    /// subscription tool) through `CloudTranscriptionService`.
    var isCloud: Bool { !isLocal }

    /// `true` when a transcription has no cost for each request: a local
    /// engine, or a subscription the user already pays for.
    var hasNoUsageCost: Bool {
        isLocal || self == .geminiSubscription
    }

    /// Keychain service slot — matches `LLMBackend.openai` so users only
    /// configure their OpenAI key once. Gemini uses its own slot because the
    /// summarization side authenticates via gcloud ADC and has no key.
    var keychainKey: String {
        switch self {
        case .whisperkit, .tinyasr, .speechAnalyzer, .geminiSubscription: ""
        case .openai: "openai"
        case .gemini: "gemini"
        }
    }

    /// Environment variable consulted when the Keychain is empty.
    /// `GOOGLE_API_KEY` is checked as an additional fallback for Gemini in
    /// `CloudTranscriptionService` — keep the picker label deterministic.
    var envVar: String? {
        switch self {
        case .whisperkit, .tinyasr, .speechAnalyzer, .geminiSubscription: nil
        case .openai: "OPENAI_API_KEY"
        case .gemini: "GEMINI_API_KEY"
        }
    }

    /// Parse a persisted config string, falling back to `.whisperkit` so a
    /// typo never breaks transcription.
    static func from(_ raw: String) -> Self {
        Self(rawValue: raw) ?? .whisperkit
    }
}
