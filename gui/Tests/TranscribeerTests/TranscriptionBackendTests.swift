import Foundation
import Testing
@testable import TranscribeerApp

struct TranscriptionBackendTests {
    @Test("Raw values match config.toml strings")
    func rawValues() {
        #expect(TranscriptionBackend.whisperkit.rawValue == "whisperkit")
        #expect(TranscriptionBackend.tinyasr.rawValue == "tinyasr")
        #expect(TranscriptionBackend.speechAnalyzer.rawValue == "speech_analyzer")
        #expect(TranscriptionBackend.openai.rawValue == "openai")
        #expect(TranscriptionBackend.gemini.rawValue == "gemini")
    }

    @Test("Keychain slots: openai shares with summarization, gemini gets its own")
    func keychainSlots() {
        // Sharing the openai slot is intentional — users only configure their
        // OpenAI key once, both transcription and summarization read it.
        #expect(TranscriptionBackend.openai.keychainKey == LLMBackend.openai.rawValue)
        // gemini uses its own slot since the LLM side authenticates via gcloud ADC.
        #expect(TranscriptionBackend.gemini.keychainKey == "gemini")
        #expect(TranscriptionBackend.whisperkit.keychainKey.isEmpty)
    }

    @Test("Local backends need no API key", arguments: [
        TranscriptionBackend.whisperkit, .tinyasr, .speechAnalyzer,
    ])
    func localBackends(backend: TranscriptionBackend) {
        #expect(backend.isLocal)
        #expect(backend.usesAPIKey == false)
        #expect(backend.keychainKey.isEmpty)
        #expect(backend.envVar == nil)
    }

    @Test("Env var fallbacks line up with the cloud APIs")
    func envVars() {
        #expect(TranscriptionBackend.whisperkit.envVar == nil)
        #expect(TranscriptionBackend.openai.envVar == "OPENAI_API_KEY")
        #expect(TranscriptionBackend.gemini.envVar == "GEMINI_API_KEY")
    }

    @Test("from(_:) falls back to whisperkit for unknown values")
    func fromFallback() {
        #expect(TranscriptionBackend.from("whisperkit") == .whisperkit)
        #expect(TranscriptionBackend.from("tinyasr") == .tinyasr)
        #expect(TranscriptionBackend.from("openai") == .openai)
        #expect(TranscriptionBackend.from("gemini") == .gemini)
        #expect(TranscriptionBackend.from("not-a-backend") == .whisperkit)
        #expect(TranscriptionBackend.from("") == .whisperkit)
    }
}
