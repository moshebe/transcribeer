import Foundation
import TranscribeerCore

// MARK: - Steps

/// The pages of the setup, in order. The raw value is saved in UserDefaults,
/// so do not reorder cases without a migration.
enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome
    case languages
    case models
    case permissions
    case summaries
    case test

    /// 1-based number for "Step 2 of 6".
    var number: Int { rawValue + 1 }

    var next: Self? { Self(rawValue: rawValue + 1) }
    var previous: Self? { Self(rawValue: rawValue - 1) }

    var title: String {
        switch self {
        case .welcome: "Welcome to Transcribeer"
        case .languages: "Which languages do you speak in meetings?"
        case .models: "Speech models"
        case .permissions: "Let Transcribeer hear the meeting"
        case .summaries: "Who writes the summaries?"
        case .test: "Test your sound"
        }
    }
}

// MARK: - Where data goes

/// Where a choice sends the meeting, shown as a badge next to it.
enum DataPlace: Equatable, Sendable {
    /// Runs on this Mac at no cost.
    case thisMac
    /// Sends data to a company's service.
    case cloud(String)
    /// Nothing runs.
    case nothing

    var label: String {
        switch self {
        case .thisMac: "On this Mac · free"
        case let .cloud(company): "Sent to \(company)"
        case .nothing: "Off"
        }
    }
}

// MARK: - Speech models

/// One speech model the setup offers for a language.
struct OnboardingSpeechModel: Equatable, Identifiable, Sendable {
    /// WhisperKit variant name, also the folder name in the model cache.
    let id: String
    let language: String
    let title: String
    let note: String
    let sizeBytes: Int64
    /// Set for ivrit.ai models, which `HebrewModelDownloader` installs.
    let hebrewEntry: ModelManifestEntry?

    /// Rounded to one decimal: a download size is an estimate.
    var sizeText: String {
        let gigabytes = Double(sizeBytes) / 1_000_000_000
        return "\(gigabytes.formatted(.number.precision(.fractionLength(1)))) GB"
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

// MARK: - Summary choices

/// What writes the summaries after the setup.
enum SummaryChoice: Hashable, Sendable {
    case subscription(SubscriptionCLI)
    case ollama
    case apiKey
    case none
}

/// What the setup found on this Mac for summaries.
struct SummaryDetection: Equatable, Sendable {
    /// Tools that are installed and signed in with a subscription.
    var readyTools: [SubscriptionCLI] = []
    /// Models in Ollama, or `nil` when Ollama does not answer.
    var ollamaModels: [String]?

    static let nothing = Self()
}

/// One row on the summaries step.
struct SummaryOption: Identifiable, Equatable, Sendable {
    let choice: SummaryChoice
    let title: String
    let note: String
    let place: DataPlace

    var id: SummaryChoice { choice }
}

/// API-key services the setup can store a key for. Gemini uses a Google Cloud
/// sign-in, not a key, so it stays in Settings.
enum APIKeyProvider: String, CaseIterable, Identifiable, Sendable {
    case openai
    case anthropic

    var id: String { rawValue }
    var backend: LLMBackend { LLMBackend.from(rawValue) }

    var displayName: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        }
    }
}

// MARK: - Plan

/// The rules of the setup, with no UI and no I/O, so tests can check them.
enum OnboardingPlan {
    // MARK: Languages

    /// English for everyone; Hebrew too when the Mac lists it as a language.
    static func defaultLanguages(preferredLanguages: [String]) -> Set<String> {
        let speaksHebrew = preferredLanguages.contains { $0.hasPrefix("he") || $0.hasPrefix("iw") }
        return speaksHebrew ? ["en", "he"] : ["en"]
    }

    /// The `language` config value for the picked languages. With one
    /// language the model is fixed; with both, the app detects the language
    /// of each recording and routes it to the right model.
    static func configLanguage(for languages: Set<String>) -> String {
        switch languages {
        case ["he"]: "he"
        case ["en"]: "en"
        default: "auto"
        }
    }

    /// Models the picked languages need. `auto` detects the language with the
    /// general model, so two languages need the English model too.
    static func speechModels(for languages: Set<String>, config: AppConfig) -> [OnboardingSpeechModel] {
        var models: [OnboardingSpeechModel] = []
        if languages.contains("he") {
            models.append(hebrewModel(named: config.hebrewWhisperModel))
        }
        if languages.contains("en") || languages.count > 1 {
            models.append(englishModel(named: config.englishWhisperModel))
        }
        return models
    }

    static func hebrewModel(named name: String) -> OnboardingSpeechModel {
        let entry = ModelManifest.all.first { $0.id == name } ?? ModelManifest.hebrewTurbo
        let best = entry.id == ModelManifest.hebrewLarge.id
        return OnboardingSpeechModel(
            id: entry.id,
            language: "he",
            title: "Hebrew",
            note: best ? "ivrit.ai, most accurate" : "ivrit.ai, made for Hebrew",
            sizeBytes: entry.sizeBytes,
            hebrewEntry: entry
        )
    }

    static func englishModel(named name: String) -> OnboardingSpeechModel {
        OnboardingSpeechModel(
            id: name.isEmpty ? AppConfig().englishWhisperModel : name,
            language: "en",
            title: "English",
            note: "Whisper, best quality",
            sizeBytes: 1_600_000_000,
            hebrewEntry: nil
        )
    }

    // MARK: Summaries

    /// The rows of the summaries step, best first: a subscription the user
    /// already pays for, then Ollama on this Mac, then a key, then off.
    static func summaryOptions(for detection: SummaryDetection) -> [SummaryOption] {
        var options = detection.readyTools.map { tool in
            SummaryOption(
                choice: .subscription(tool),
                title: "My \(subscriptionName(tool)) subscription",
                note: "Found on this Mac and signed in. Included in your plan.",
                place: .cloud(company(of: tool))
            )
        }
        if let models = detection.ollamaModels {
            options.append(SummaryOption(
                choice: .ollama,
                title: "Ollama, on this Mac",
                note: models.isEmpty
                    ? "Found, but no model is installed yet. Nothing leaves your Mac."
                    : "Found. Nothing leaves your Mac.",
                place: .thisMac
            ))
        }
        options.append(SummaryOption(
            choice: .apiKey,
            title: "An API key",
            note: "OpenAI or Anthropic. Each summary costs a little on your API account.",
            place: .cloud("OpenAI or Anthropic")
        ))
        options.append(SummaryOption(
            choice: .none,
            title: "No summaries",
            note: "You get the transcript only. Turn summaries on later in Settings.",
            place: .nothing
        ))
        return options
    }

    /// The pick that is on when the step opens. On a first run it is the
    /// first option found on this Mac. When a user who finished the setup
    /// runs it again, it is their current setting.
    static func initialChoice(config: AppConfig, detection: SummaryDetection, keepCurrent: Bool) -> SummaryChoice {
        let options = summaryOptions(for: detection).map(\.choice)
        let fallback = options.first ?? .none
        guard keepCurrent else { return fallback }
        if config.pipelineMode != "record+transcribe+summarize" { return .none }
        let backend = LLMBackend.from(config.llmBackend)
        let current: SummaryChoice = switch backend {
        case .ollama: .ollama
        case .openai, .anthropic, .gemini: .apiKey
        case .claudeSubscription, .codexSubscription, .cursorSubscription:
            backend.subscriptionCLI.map(SummaryChoice.subscription) ?? .none
        }
        return options.contains(current) ? current : fallback
    }

    /// Write the pick into the config. The API key itself goes to the
    /// Keychain through the caller.
    static func apply(
        _ choice: SummaryChoice,
        keyProvider: APIKeyProvider,
        detection: SummaryDetection,
        to config: inout AppConfig
    ) {
        let backend: LLMBackend
        switch choice {
        case .none:
            if config.pipelineMode == "record+transcribe+summarize" {
                config.pipelineMode = "record+transcribe"
            }
            return
        case let .subscription(tool):
            backend = LLMBackend.allCases.first { $0.subscriptionCLI == tool } ?? .claudeSubscription
        case .ollama:
            backend = .ollama
        case .apiKey:
            backend = keyProvider.backend
        }
        if config.pipelineMode == "record+transcribe" {
            config.pipelineMode = "record+transcribe+summarize"
        }
        let keepModel = config.llmBackend == backend.rawValue && !config.llmModel.isEmpty
        config.llmBackend = backend.rawValue
        if !keepModel {
            let available = backend == .ollama ? detection.ollamaModels ?? [] : []
            config.llmModel = SummarizationCatalog.defaultModel(for: backend, availableModels: available)
        }
    }

    static func subscriptionName(_ tool: SubscriptionCLI) -> String {
        switch tool {
        case .claude: "Claude"
        case .codex: "ChatGPT"
        case .cursor: "Cursor"
        }
    }

    static func company(of tool: SubscriptionCLI) -> String {
        switch tool {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .cursor: "Cursor"
        }
    }
}
