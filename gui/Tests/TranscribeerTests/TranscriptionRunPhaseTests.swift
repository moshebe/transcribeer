import Testing
@testable import TranscribeerApp

/// While the mic speakers are separated (or the job waits for its turn), the
/// progress stays at 100%, so the stage text says what runs.
@MainActor
struct TranscriptionRunPhaseTests {
    @Test("Speaker separation shows its own stage text on any backend")
    func separatingSpeakersText() {
        let run = TranscriptionRun()
        run.begin()
        #expect(run.phase == nil, "a local run without separation has no stage text")
        run.isSeparatingSpeakers = true
        #expect(run.phase == "Separating speakers…")
        run.cloudBackendName = "OpenAI"
        #expect(run.phase == "Separating speakers…", "wins over the cloud step")
    }

    @Test("A new run and the end of a run clear the separation stage")
    func beginAndEndClear() {
        let run = TranscriptionRun()
        run.isSeparatingSpeakers = true
        run.end()
        #expect(!run.isSeparatingSpeakers)
        run.isSeparatingSpeakers = true
        run.begin()
        #expect(!run.isSeparatingSpeakers)
    }
}
