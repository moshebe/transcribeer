import Foundation
import Testing
import enum TranscribeerCore.ModelManifest
@testable import TranscribeerApp

struct OnboardingStepTests {
    @Test("Six steps, numbered from 1, in the order of the setup")
    func order() {
        #expect(OnboardingStep.allCases.count == 6)
        #expect(OnboardingStep.welcome.number == 1)
        #expect(OnboardingStep.test.number == 6)
        #expect(OnboardingStep.welcome.previous == nil)
        #expect(OnboardingStep.test.next == nil)
        #expect(OnboardingStep.models.next == .permissions)
    }
}

struct OnboardingLanguageTests {
    @Test("Language config value for the picked languages",
          arguments: [
              (Set(["he"]), "he"),
              (Set(["en"]), "en"),
              (Set(["en", "he"]), "auto"),
          ])
    func configLanguage(languages: Set<String>, expected: String) {
        #expect(OnboardingPlan.configLanguage(for: languages) == expected)
    }

    @Test("Hebrew only needs just the Hebrew model")
    func hebrewOnly() {
        let models = OnboardingPlan.speechModels(for: ["he"], config: AppConfig())
        #expect(models.map(\.id) == [ModelManifest.hebrewTurbo.id])
        #expect(models.first?.hebrewEntry != nil)
    }

    @Test("Two languages need the English model too, because it finds the language")
    func bothLanguages() {
        let models = OnboardingPlan.speechModels(for: ["en", "he"], config: AppConfig())
        #expect(models.map(\.language) == ["he", "en"])
    }

    @Test("The Hebrew row follows the Hebrew model in Settings")
    func hebrewModelFromConfig() {
        var config = AppConfig()
        config.hebrewWhisperModel = ModelManifest.hebrewLarge.id
        let model = OnboardingPlan.speechModels(for: ["he"], config: config).first
        #expect(model?.id == ModelManifest.hebrewLarge.id)
        #expect(model?.note.contains("most accurate") == true)
    }
}

struct OnboardingSummaryPlanTests {
    @Test("Options: signed-in subscriptions first, then Ollama, a key and off")
    func optionOrder() {
        let detection = SummaryDetection(readyTools: [.claude], ollamaModels: ["llama3"])
        let choices = OnboardingPlan.summaryOptions(for: detection).map(\.choice)
        #expect(choices == [.subscription(.claude), .ollama, .apiKey, .none])
    }

    @Test("Each option says where the transcript goes")
    func places() {
        let detection = SummaryDetection(readyTools: [.codex], ollamaModels: [])
        let places = OnboardingPlan.summaryOptions(for: detection).map(\.place)
        #expect(places == [.cloud("OpenAI"), .thisMac, .cloud("OpenAI or Anthropic"), .nothing])
    }

    @Test("Ollama that does not answer is not offered")
    func noOllama() {
        let choices = OnboardingPlan.summaryOptions(for: .nothing).map(\.choice)
        #expect(choices == [.apiKey, .none])
    }

    @Test("A first run picks the first option found; a second run keeps the setting")
    func initialChoice() {
        let detection = SummaryDetection(readyTools: [.claude], ollamaModels: ["llama3"])
        var config = AppConfig()
        #expect(OnboardingPlan.initialChoice(config: config, detection: detection, keepCurrent: false)
            == .subscription(.claude))
        config.llmBackend = "ollama"
        #expect(OnboardingPlan.initialChoice(config: config, detection: detection, keepCurrent: true) == .ollama)
        config.pipelineMode = "record+transcribe"
        #expect(OnboardingPlan.initialChoice(config: config, detection: detection, keepCurrent: true) == .none)
    }

    @Test("A subscription pick sets the backend, a model and turns summaries on")
    func applySubscription() {
        var config = AppConfig()
        config.pipelineMode = "record+transcribe"
        OnboardingPlan.apply(.subscription(.claude), keyProvider: .openai, detection: .nothing, to: &config)
        #expect(config.llmBackend == "claude_subscription")
        #expect(config.llmModel == "sonnet")
        #expect(config.pipelineMode == "record+transcribe+summarize")
    }

    @Test("An Ollama pick uses a model that is installed")
    func applyOllama() {
        var config = AppConfig()
        config.llmBackend = "anthropic"
        let detection = SummaryDetection(readyTools: [], ollamaModels: ["qwen3:8b"])
        OnboardingPlan.apply(.ollama, keyProvider: .openai, detection: detection, to: &config)
        #expect(config.llmBackend == "ollama")
        #expect(config.llmModel == "qwen3:8b")
    }

    @Test("No summaries turns only the summary off, never the transcript")
    func applyNone() {
        var config = AppConfig()
        OnboardingPlan.apply(.none, keyProvider: .openai, detection: .nothing, to: &config)
        #expect(config.pipelineMode == "record+transcribe")

        config.pipelineMode = "record-only"
        OnboardingPlan.apply(.none, keyProvider: .openai, detection: .nothing, to: &config)
        #expect(config.pipelineMode == "record-only")
    }

    @Test("The same backend keeps the model the user picked before")
    func keepsModel() {
        var config = AppConfig()
        config.llmBackend = "anthropic"
        config.llmModel = "my-custom-model"
        OnboardingPlan.apply(.apiKey, keyProvider: .anthropic, detection: .nothing, to: &config)
        #expect(config.llmModel == "my-custom-model")
    }
}

struct OnboardingPermissionAdviceTests {
    @Test("The setup asks only for the microphone and the meeting audio")
    func kinds() {
        #expect(OnboardingPermissionAdvice.kinds == [.microphone, .systemAudio])
    }

    @Test("Before macOS asks, the row explains why and offers Allow")
    func notAsked() {
        let advice = OnboardingPermissionAdvice.advice(for: .systemAudio, status: .notDetermined)
        #expect(advice.actionTitle == "Allow…")
        #expect(advice.fallback == nil)
        #expect(!advice.reason.isEmpty)
    }

    @Test("A refused permission says what does not work and where to turn it on",
          arguments: [PermissionKind.microphone, .systemAudio])
    func refused(kind: PermissionKind) {
        let advice = OnboardingPermissionAdvice.advice(for: kind, status: .denied)
        #expect(advice.actionTitle == "Open System Settings")
        let fallback = advice.fallback ?? ""
        #expect(fallback.contains("Without it"))
        #expect(fallback.contains("System Settings > Privacy & Security"))
    }

    @Test("A status the app cannot read is treated as not asked, not as refused")
    func unknown() {
        let advice = OnboardingPermissionAdvice.advice(for: .systemAudio, status: .unknown)
        #expect(advice.fallback == nil)
        #expect(!advice.isGranted)
    }
}

struct OnboardingChecklistTests {
    @Test("The checklist shows permissions, models and summaries")
    func checklist() {
        let hebrew = OnboardingPlan.hebrewModel(named: "")
        let english = OnboardingPlan.englishModel(named: "")
        var config = AppConfig()
        config.pipelineMode = "record+transcribe"
        let checks = OnboardingPlan.checklist(
            microphone: .granted,
            systemAudio: .denied,
            models: [(hebrew, false, 0.45), (english, true, nil)],
            config: config
        )
        #expect(checks.map(\.state) == ["Allowed", "Not allowed", "Downloading, 45%", "Ready", "Off"])
        #expect(checks.map(\.tone) == [.good, .warning, .working, .good, .off])
    }
}

struct OnboardingSoundTestStartTests {
    @Test("The test starts by itself only when no prompt can appear", arguments: [
        ([PermissionStatus.granted, .granted], true),
        ([.granted, .denied], true),
        ([.denied, .denied], false),
        ([.granted, .notDetermined], false),
        ([.granted, .unknown], false),
    ])
    func startsByItself(statuses: [PermissionStatus], expected: Bool) {
        #expect(OnboardingPlan.testStartsByItself(statuses: statuses) == expected)
    }
}

struct AudioLevelMeterTests {
    @Test("Level to segments", arguments: [
        (Float(0), 0), (0.005, 0), (0.02, 1), (0.5, 10), (1, 20), (3, 20), (-1, 0),
    ])
    func segments(level: Float, expected: Int) {
        #expect(AudioLevelMeter.litSegments(level) == expected)
    }

    @Test("VoiceOver value")
    func accessibilityValue() {
        #expect(AudioLevelMeter.accessibilityValue(0) == "Silent")
        #expect(AudioLevelMeter.accessibilityValue(0.5) == "Good")
        #expect(AudioLevelMeter.accessibilityValue(0.95) == "Very loud")
    }
}

// MARK: - Summaries step

@MainActor
struct OnboardingSummariesModelTests {
    @Test("Continue waits for the search, then picks the first option found")
    func detect() async {
        let model = OnboardingSummariesModel()
        #expect(!model.canContinue)
        let services = makeFakeServices(detection: SummaryDetection(readyTools: [.claude], ollamaModels: nil))
        await model.detect(services: services, config: AppConfig()) { _ in .subscription(.claude) }
        #expect(model.choice == .subscription(.claude))
        #expect(model.canContinue)
    }

    @Test("An API key pick needs a key; the key goes to the Keychain, not the config")
    func apiKey() async throws {
        let keychain = FakeKeychain()
        let services = makeFakeServices(keychain: keychain)
        let model = OnboardingSummariesModel()
        await model.detect(services: services, config: AppConfig()) { _ in .apiKey }
        model.keyProvider = .anthropic
        #expect(!model.canContinue)
        model.keyText = "  sk-test-123  "
        #expect(model.canContinue)

        var config = AppConfig()
        model.apply(to: &config, services: services)
        #expect(keychain.keys[.anthropic] == "sk-test-123")
        #expect(config.llmBackend == "anthropic")
        #expect(model.keyText.isEmpty)
    }

    @Test("A key saved before is enough to go on")
    func storedKey() async {
        let keychain = FakeKeychain()
        keychain.keys[.openai] = "saved"
        let model = OnboardingSummariesModel()
        await model.detect(services: makeFakeServices(keychain: keychain), config: AppConfig()) { _ in .apiKey }
        #expect(model.canContinue)
    }
}
