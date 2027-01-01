import Foundation

/// One line of the "Ready to record" list on the last step.
struct OnboardingCheck: Equatable, Identifiable {
    enum Tone: Equatable {
        case good
        case working
        case warning
        case off
    }

    let name: String
    let state: String
    let tone: Tone

    var id: String { name }
}

extension OnboardingPlan {
    /// What is ready, what is still on its way, and what is off.
    static func checklist(
        microphone: PermissionStatus,
        systemAudio: PermissionStatus,
        models: [(model: OnboardingSpeechModel, installed: Bool, progress: Double?)],
        config: AppConfig
    ) -> [OnboardingCheck] {
        var checks = [
            permissionCheck(.microphone, status: microphone),
            permissionCheck(.systemAudio, status: systemAudio),
        ]
        checks += models.map { item in
            let name = "\(item.model.title) model"
            if item.installed { return OnboardingCheck(name: name, state: "Ready", tone: .good) }
            if let progress = item.progress {
                let percent = progress.formatted(.percent.precision(.fractionLength(0)))
                return OnboardingCheck(name: name, state: "Downloading, \(percent)", tone: .working)
            }
            return OnboardingCheck(name: name, state: "Downloads at the first recording", tone: .working)
        }
        checks.append(summaryCheck(config: config))
        return checks
    }

    /// The sound test starts when the step opens only if no source would
    /// show a macOS prompt, and at least one source can give a level.
    static func testStartsByItself(statuses: [PermissionStatus]) -> Bool {
        statuses.allSatisfy { $0 == .granted || $0 == .denied } && statuses.contains(.granted)
    }

    private static func permissionCheck(_ kind: PermissionKind, status: PermissionStatus) -> OnboardingCheck {
        let name = OnboardingPermissionAdvice.title(kind)
        return switch status {
        case .granted: OnboardingCheck(name: name, state: "Allowed", tone: .good)
        case .denied: OnboardingCheck(name: name, state: "Not allowed", tone: .warning)
        case .notDetermined, .unknown:
            OnboardingCheck(name: name, state: "macOS asks at the first recording", tone: .working)
        }
    }

    static func summaryCheck(config: AppConfig) -> OnboardingCheck {
        guard config.pipelineMode == "record+transcribe+summarize" else {
            return OnboardingCheck(name: "Summaries", state: "Off", tone: .off)
        }
        let state = switch LLMBackend.from(config.llmBackend) {
        case .claudeSubscription: "Claude subscription"
        case .codexSubscription: "ChatGPT subscription"
        case .cursorSubscription: "Cursor subscription"
        case .ollama: "Ollama, on this Mac"
        case .openai: "OpenAI API key"
        case .anthropic: "Anthropic API key"
        case .gemini: "Gemini, Google Cloud"
        }
        return OnboardingCheck(name: "Summaries", state: state, tone: .good)
    }
}
