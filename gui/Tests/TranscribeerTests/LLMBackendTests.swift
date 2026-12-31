import Foundation
import Testing
@testable import TranscribeerApp

struct LLMBackendTests {
    @Test("Raw values match config.toml strings")
    func rawValues() {
        #expect(LLMBackend.ollama.rawValue == "ollama")
        #expect(LLMBackend.openai.rawValue == "openai")
        #expect(LLMBackend.anthropic.rawValue == "anthropic")
        #expect(LLMBackend.gemini.rawValue == "gemini")
    }

    @Test("env vars match the ones SummarizationService reads")
    func envVars() {
        #expect(LLMBackend.openai.envVar == "OPENAI_API_KEY")
        #expect(LLMBackend.anthropic.envVar == "ANTHROPIC_API_KEY")
        #expect(LLMBackend.gemini.envVar == nil)
        #expect(LLMBackend.ollama.envVar == nil)
    }

    @Test("from(_:) falls back to ollama for unknown values")
    func fromUnknown() {
        #expect(LLMBackend.from("openai") == .openai)
        #expect(LLMBackend.from("not-a-backend") == .ollama)
        #expect(LLMBackend.from("") == .ollama)
    }

    @Test("Subscription backends run a command-line tool and have no usage cost")
    func subscriptionBackends() {
        #expect(LLMBackend.claudeSubscription.rawValue == "claude_subscription")
        #expect(LLMBackend.codexSubscription.rawValue == "codex_subscription")
        #expect(LLMBackend.claudeSubscription.subscriptionCLI == .claude)
        #expect(LLMBackend.codexSubscription.subscriptionCLI == .codex)
        for backend in [LLMBackend.claudeSubscription, .codexSubscription] {
            #expect(backend.auth == .subscriptionCLI)
            #expect(backend.envVar == nil)
            #expect(backend.hasNoUsageCost)
        }
        #expect(LLMBackend.ollama.hasNoUsageCost)
        #expect(LLMBackend.openai.hasNoUsageCost == false)
        #expect(LLMBackend.anthropic.subscriptionCLI == nil)
    }

    @MainActor
    @Test("A subscription summary has no cost", arguments: ["claude_subscription", "codex_subscription"])
    func subscriptionCost(backend: String) {
        let cost = PricingCatalog.summarizationCost(
            backend: backend,
            model: "sonnet",
            inputTokens: 10_000,
            outputTokens: 500,
        )
        #expect(cost == 0)
    }
}
