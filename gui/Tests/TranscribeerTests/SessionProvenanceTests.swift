import Foundation
import Testing
@testable import TranscribeerApp

struct SessionProvenanceTests {
    private func usage(_ backend: String) -> PipelineUsage {
        PipelineUsage(
            backend: backend,
            model: "m",
            inputTokens: nil,
            outputTokens: nil,
            audioSeconds: nil,
            costUSD: nil,
            durationSeconds: 1,
            completedAt: Date(timeIntervalSince1970: 0),
        )
    }

    @Test("Says where the transcript and the summary were made")
    func line() {
        #expect(SessionProvenance.line(transcription: usage("tinyasr"), summary: usage("claude_subscription"))
            == "Transcribed on this Mac · Summarized with Claude (cloud)")
        #expect(SessionProvenance.line(transcription: usage("openai"), summary: nil)
            == "Transcribed with OpenAI (cloud)")
        #expect(SessionProvenance.line(transcription: nil, summary: nil) == nil)
    }

    @Test("Only on-device transcription says it stayed on this Mac", arguments: TranscriptionBackend.allCases)
    func localBackends(backend: TranscriptionBackend) {
        let place = SessionProvenance.place(transcriptionBackend: backend.rawValue)
        #expect((place == "on this Mac") == backend.isLocal)
    }

    @Test("A backend this version does not know shows its name")
    func unknownBackend() {
        #expect(SessionProvenance.place(transcriptionBackend: "future") == "with future")
        #expect(SessionProvenance.place(summaryBackend: "future") == "with future")
    }
}
