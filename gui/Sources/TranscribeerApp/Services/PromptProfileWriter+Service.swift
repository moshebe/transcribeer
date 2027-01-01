import Foundation

/// Which service writes a profile, where it runs, and whether it is ready.
/// The service and model are those of Settings → Summarization.
extension PromptProfileWriter {
    enum Readiness: Equatable {
        case checking
        case ready
        /// Why it can't run, in one sentence. The fix is on the Summarization page.
        case notReady(String)
    }

    /// Reads the sign-in state of each kind of service. Tests pass a fake.
    struct ServiceProbe {
        var hasAPIKey: @Sendable (LLMBackend) async -> Bool
        var gcloudReady: @Sendable () async -> Bool
        var tool: @Sendable (SubscriptionCLI) async -> SubscriptionCLI.Status

        static let live = Self(
            hasAPIKey: { backend in
                if let key = KeychainHelper.getAPIKey(backend: backend.rawValue), !key.isEmpty { return true }
                guard let name = backend.envVar else { return false }
                return !(ProcessInfo.processInfo.environment[name] ?? "").isEmpty
            },
            gcloudReady: { await GCloudAuth.status().isReady },
            tool: { await $0.status() },
        )
    }

    /// One line on what runs the call and where the description goes.
    static func placeLine(config: AppConfig) -> String {
        let backend = LLMBackend.from(config.llmBackend)
        let model = config.llmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = QueueText.summaryPlace(backend) + (model.isEmpty ? "" : " · \(model)")
        switch backend {
        case .ollama:
            if isLocalHost(config.ollamaHost) {
                return "Uses \(service) on this Mac. Only your description is used, never a meeting."
            }
            let host = OllamaHost.baseURL(config.ollamaHost)?.host ?? config.ollamaHost
            return "Uses \(service) on \(host). Only your description is sent, never a meeting."
        default:
            return "Uses \(service). Sends only your description to \(company(of: backend)), never a meeting."
        }
    }

    static func company(of backend: LLMBackend) -> String {
        if let tool = backend.subscriptionCLI { return OnboardingPlan.company(of: tool) }
        return switch backend {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Google"
        default: QueueText.summaryPlace(backend)
        }
    }

    static func isLocalHost(_ host: String) -> Bool {
        guard let name = OllamaHost.baseURL(host)?.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(name)
    }

    /// Whether the summary service can run now.
    static func readiness(config: AppConfig, probe: ServiceProbe = .live) async -> Readiness {
        let backend = LLMBackend.from(config.llmBackend)
        let model = config.llmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty, backend.subscriptionCLI == nil {
            return .notReady("No model is chosen for summaries.")
        }
        switch backend.auth {
        case .localEndpoint:
            return OllamaHost.baseURL(config.ollamaHost) == nil
                ? .notReady("The Ollama address is not valid.")
                : .ready
        case .apiKey:
            return await probe.hasAPIKey(backend)
                ? .ready
                : .notReady("There is no API key for \(QueueText.summaryPlace(backend)).")
        case .gcloudADC:
            return await probe.gcloudReady() ? .ready : .notReady("Gemini needs a Google Cloud sign-in.")
        case .subscriptionCLI:
            guard let tool = backend.subscriptionCLI else { return .notReady("Unknown service.") }
            let status = await probe.tool(tool)
            if status.executable == nil { return .notReady("\(tool.productName) is not installed.") }
            if status.usesAPIKey {
                return .notReady("\(tool.productName) is signed in with an API key, not with your plan.")
            }
            return status.signedIn ? .ready : .notReady("\(tool.productName) is not signed in.")
        }
    }
}
