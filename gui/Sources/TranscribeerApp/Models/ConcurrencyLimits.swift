import Foundation

/// Where one stage of a processing job runs. Each place has its own limit on
/// how many jobs run there at once.
enum ProcessingLane: Hashable, CaseIterable, Sendable {
    /// This Mac: WhisperKit, TinyASR, Apple Speech and Ollama. One job at a
    /// time for transcription and summary together.
    case local
    case apiTranscription
    case apiSummary
    case subscriptionTranscription
    case subscriptionSummary

    static func transcription(_ backend: TranscriptionBackend) -> Self {
        switch backend {
        case .whisperkit, .tinyasr, .speechAnalyzer: .local
        case .openai, .gemini: .apiTranscription
        case .geminiSubscription: .subscriptionTranscription
        }
    }

    static func summary(_ backend: LLMBackend) -> Self {
        switch backend.auth {
        case .localEndpoint: .local
        case .apiKey, .gcloudADC: .apiSummary
        case .subscriptionCLI: .subscriptionSummary
        }
    }
}

/// How many jobs run at once in each lane. Stored under `[pipeline]` in
/// config.toml. This Mac is not a setting: it always runs one job.
struct ConcurrencyLimits: Equatable, Sendable {
    static let apiRange = 1...6
    static let subscriptionTranscriptionRange = 1...2
    static let subscriptionSummaryRange = 1...3

    var apiTranscriptions = 2
    var apiSummaries = 3
    var subscriptionTranscriptions = 1
    var subscriptionSummaries = 2

    /// Each value moved into its range, so a hand-edited file cannot ask for
    /// zero or for more than the service allows.
    var clamped: Self {
        Self(
            apiTranscriptions: Self.clamp(apiTranscriptions, Self.apiRange),
            apiSummaries: Self.clamp(apiSummaries, Self.apiRange),
            subscriptionTranscriptions: Self.clamp(subscriptionTranscriptions, Self.subscriptionTranscriptionRange),
            subscriptionSummaries: Self.clamp(subscriptionSummaries, Self.subscriptionSummaryRange),
        )
    }

    func limit(for lane: ProcessingLane) -> Int {
        let safe = clamped
        return switch lane {
        case .local: 1
        case .apiTranscription: safe.apiTranscriptions
        case .apiSummary: safe.apiSummaries
        case .subscriptionTranscription: safe.subscriptionTranscriptions
        case .subscriptionSummary: safe.subscriptionSummaries
        }
    }

    static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
