import Foundation
import Testing
@testable import TranscribeerApp

/// Back-to-back meetings: processing an earlier recording must never take the
/// UI (or the Record button) away from a recording in progress.
@MainActor
struct PipelineQueueTests {
    private let recording = AppState.recording(startTime: Date(timeIntervalSince1970: 0))

    @Test("Processing phases don't replace a recording in progress", arguments: [
        AppState.transcribing,
        .summarizing,
        .awaitingPostRecordingChoice,
        .done(sessionPath: "/tmp/earlier", outcome: .summaryReady),
        .error("Transcription failed"),
    ])
    func processingStateDoesNotOverrideRecording(phase: AppState) {
        let runner = PipelineRunner()
        runner.state = recording

        runner.setProcessingState(phase)

        #expect(runner.state == recording)
        #expect(runner.processingState == phase)
    }

    @Test("Processing phases show when no recording is in progress")
    func processingStateShowsWhenIdle() {
        let runner = PipelineRunner()

        runner.setProcessingState(.summarizing)

        #expect(runner.state == .summarizing)
    }

    @Test("A new recording can start while an earlier one is processing")
    func recordingIsNotBlockedByProcessing() {
        let runner = PipelineRunner()
        runner.setProcessingState(.transcribing)

        // `startRecording` only refuses a second concurrent recording.
        #expect(!runner.state.isRecording)
        #expect(runner.state.isBusy)
    }

    // MARK: - Recording end

    @Test("Ending capture clears the recording state")
    func releaseClearsRecording() {
        let runner = PipelineRunner()
        runner.state = recording

        runner.releaseRecordingState()

        #expect(runner.state == .idle)
    }

    @Test("Releasing leaves a non-recording state alone")
    func releaseKeepsOtherStates() {
        let runner = PipelineRunner()
        runner.state = .awaitingPostRecordingChoice

        runner.releaseRecordingState()

        #expect(runner.state == .awaitingPostRecordingChoice)
    }

    // MARK: - Queue contents

    private func job(_ session: URL, _ job: QueuedSession.Job, results: Box) -> QueuedSession {
        QueuedSession(session: session, config: AppConfig(), job: job) { results.values.append($0) }
    }

    /// Collects job results; the queue calls completions on the main actor.
    private final class Box {
        var values: [PipelineRunner.CLIResult] = []
    }

    @Test("A duplicate job for the same session and kind is rejected")
    func duplicateJobRejected() async {
        let runner = PipelineRunner()
        let results = Box()
        let session = URL(fileURLWithPath: "/tmp/queued-a")
        let transcribe = QueuedSession.Job.transcribe(languageOverride: nil, backendOverride: nil)

        #expect(runner.enqueueProcessing(job(session, transcribe, results: results)))
        #expect(!runner.enqueueProcessing(job(session, transcribe, results: results)))
        #expect(runner.enqueueProcessing(job(session, .summarize(profile: nil, overrides: .init()), results: results)))
        #expect(runner.queuedSessionCount == 2)

        runner.removeFromQueue(session)
        #expect(!runner.isProcessingActive)
    }

    @Test("A recording job and a transcribe job of one session are duplicates")
    func recordingAndTranscribeAreDuplicates() async {
        let runner = PipelineRunner()
        let results = Box()
        let session = URL(fileURLWithPath: "/tmp/queued-rec")
        let transcribe = QueuedSession.Job.transcribe(languageOverride: nil, backendOverride: nil)

        #expect(runner.enqueueProcessing(job(session, .recording(summarize: true), results: results)))
        // A second transcription of the same call costs money twice.
        #expect(!runner.enqueueProcessing(job(session, transcribe, results: results)))
        runner.removeFromQueue(session)

        #expect(runner.enqueueProcessing(job(session, transcribe, results: results)))
        #expect(!runner.enqueueProcessing(job(session, .recording(summarize: false), results: results)))
        #expect(runner.queuedSessionCount == 1)

        runner.removeFromQueue(session)
        #expect(!runner.isProcessingActive)
    }

    @Test("Waiting jobs report their position and can be removed")
    func removeFromQueue() async {
        let runner = PipelineRunner()
        let results = Box()
        let first = URL(fileURLWithPath: "/tmp/queued-1")
        let second = URL(fileURLWithPath: "/tmp/queued-2")
        let transcribe = QueuedSession.Job.transcribe(languageOverride: nil, backendOverride: nil)
        runner.enqueueProcessing(job(first, transcribe, results: results))
        runner.enqueueProcessing(job(second, transcribe, results: results))

        #expect(runner.queuePosition(of: first) == 1)
        #expect(runner.queuePosition(of: second) == 2)

        runner.removeFromQueue(first)

        #expect(runner.queuePosition(of: first) == nil)
        #expect(runner.queuePosition(of: second) == 1)
        #expect(results.values.map(\.error) == ["Cancelled"])

        runner.removeFromQueue(second)
        #expect(!runner.isProcessingActive)
    }
}
