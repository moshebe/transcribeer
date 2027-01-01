import Foundation
import Testing
@testable import TranscribeerCore
@testable import TranscribeerApp

/// While the mic speakers are separated, or the job waits for the recording
/// or for its turn, the progress stays at 100%, so the stage text says why.
@MainActor
struct TranscriptionRunPhaseTests {
    @Test(
        "Each speaker separation stage has its own text on any backend",
        arguments: [
            (DiarizationGate.Stage.waitingForRecording, "Separating speakers after the recording…"),
            (DiarizationGate.Stage.waitingForTurn, "Waiting to separate speakers…"),
            (DiarizationGate.Stage.running, "Separating speakers…"),
        ]
    )
    func stageText(stage: DiarizationGate.Stage, text: String) {
        let run = TranscriptionRun()
        run.begin()
        #expect(run.phase == nil, "a local run without separation has no stage text")
        run.speakerStage = stage
        #expect(run.phase == text)
        run.cloudBackendName = "OpenAI"
        #expect(run.phase == text, "wins over the cloud step")
    }

    @Test("A new run and the end of a run clear the separation stage")
    func beginAndEndClear() {
        let run = TranscriptionRun()
        run.speakerStage = .running
        run.end()
        #expect(run.speakerStage == nil)
        run.speakerStage = .waitingForRecording
        run.begin()
        #expect(run.speakerStage == nil)
    }

    @Test("A recording start and end pause and free the speaker separation gate")
    func recordingPausesGate() async throws {
        let runner = PipelineRunner()
        let gate = DiarizationGate()
        runner.diarizationGate = gate
        runner.state = .recording(startTime: Date())
        try await waitUntil { await gate.isPausedForRecording }
        runner.state = .idle
        try await waitUntil { await !gate.isPausedForRecording }
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<6_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("condition not met in time")
    }
}
