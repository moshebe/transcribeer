import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct RecordingPageTextTests {
    @Test("Elapsed time", arguments: [
        (0.0, "0:00"),
        (59.9, "0:59"),
        (767.0, "12:47"),
        (3767.0, "1:02:47"),
        (-5.0, "0:00"),
    ])
    func elapsed(seconds: TimeInterval, text: String) {
        #expect(RecordingPageText.elapsed(seconds) == text)
    }

    @Test("Each source has a warning only when it needs action")
    func warnings() {
        for source in RecordingPageText.Source.allCases {
            #expect(RecordingPageText.warning(.good, source: source) == nil)
            #expect(RecordingPageText.warning(.quiet, source: source) == nil)
            #expect(RecordingPageText.warning(.silent, source: source) != nil)
            #expect(RecordingPageText.warning(.notSaved, source: source) != nil)
        }
    }

    @Test("A quiet microphone is low; a quiet meeting is only quiet")
    func quietWords() {
        #expect(RecordingPageText.status(.quiet, source: .microphone) == "Low level")
        #expect(RecordingPageText.status(.quiet, source: .system) == "Quiet")
    }

    @Test("The plan line follows the pipeline settings")
    func plan() {
        var config = AppConfig()
        config.promptOnStop = false
        config.transcriptionBackend = "openai"
        config.llmBackend = "anthropic"
        config.pipelineMode = "record+transcribe+summarize"
        #expect(RecordingPageText.plan(config: config)
            == "After you stop: transcribe with OpenAI (cloud), then summarize with Claude (cloud).")

        config.pipelineMode = "record+transcribe"
        #expect(RecordingPageText.plan(config: config) == "After you stop: transcribe with OpenAI (cloud).")

        config.pipelineMode = "record-only"
        #expect(RecordingPageText.plan(config: config).contains("Nothing else runs"))

        config.promptOnStop = true
        #expect(RecordingPageText.plan(config: config).contains("asks what to do"))
    }
}
