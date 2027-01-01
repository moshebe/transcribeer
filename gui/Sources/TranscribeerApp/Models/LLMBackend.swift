import Foundation

/// Supported summarization backends.
///
/// Single source of truth for the Settings picker, `SummarizationService`,
/// `AppConfig` persistence, and the API-key status pill.
enum LLMBackend: String, CaseIterable, Identifiable, Sendable {
    case ollama
    case openai
    case anthropic
    case gemini
    /// Claude Code, signed in with a Claude subscription. No API key.
    case claudeSubscription = "claude_subscription"
    /// Codex, signed in with a ChatGPT subscription. No API key.
    case codexSubscription = "codex_subscription"
    /// Cursor Agent, signed in with a Cursor subscription. No API key.
    case cursorSubscription = "cursor_subscription"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ollama: "Ollama"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Gemini"
        case .claudeSubscription: "Claude subscription (Claude Code)"
        case .codexSubscription: "ChatGPT subscription (Codex)"
        case .cursorSubscription: "Cursor subscription"
        }
    }

    /// The command-line tool that runs this backend, when it has one.
    var subscriptionCLI: SubscriptionCLI? {
        switch self {
        case .claudeSubscription: .claude
        case .codexSubscription: .codex
        case .cursorSubscription: .cursor
        case .ollama, .openai, .anthropic, .gemini: nil
        }
    }

    /// `true` when a summary has no cost for each request: a local model, or
    /// a subscription the user already pays for.
    var hasNoUsageCost: Bool {
        self == .ollama || subscriptionCLI != nil
    }

    /// Environment variable checked as a fallback for the API key when the
    /// Keychain is empty. `nil` for backends that don't use an API key.
    var envVar: String? {
        switch self {
        case .openai: "OPENAI_API_KEY"
        case .anthropic: "ANTHROPIC_API_KEY"
        case .gemini, .ollama, .claudeSubscription, .codexSubscription, .cursorSubscription: nil
        }
    }

    /// How this backend authenticates at runtime.
    enum AuthMode: Equatable, Sendable {
        case apiKey            // openai, anthropic
        case gcloudADC         // gemini (via `gcloud auth application-default`)
        case localEndpoint     // ollama
        case subscriptionCLI   // claude_subscription, codex_subscription, cursor_subscription
    }

    var auth: AuthMode {
        switch self {
        case .openai, .anthropic: .apiKey
        case .gemini: .gcloudADC
        case .ollama: .localEndpoint
        case .claudeSubscription, .codexSubscription, .cursorSubscription: .subscriptionCLI
        }
    }

    /// Parse a persisted config string, falling back to `.ollama` for unknown
    /// values so a typo in config.toml never crashes the app.
    static func from(_ raw: String) -> Self {
        Self(rawValue: raw) ?? .ollama
    }
}
