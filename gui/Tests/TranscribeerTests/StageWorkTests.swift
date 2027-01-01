import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct StageWorkTests {
    private let session = URL(fileURLWithPath: "/tmp/stage-work-a")
    private let other = URL(fileURLWithPath: "/tmp/stage-work-b")

    private func item(_ session: URL, _ job: QueuedSession.Job) -> QueuedSession {
        QueuedSession(session: session, config: AppConfig(), job: job)
    }

    private let transcribe = QueuedSession.Job.transcribe(languageOverride: nil, backendOverride: nil)
    private let summarize = QueuedSession.Job.summarize(profile: nil, overrides: .init())

    @Test("A session that records or saves its audio is not idle")
    func recordingLane() {
        let runner = PipelineRunner()
        runner.recordingLaneSessions = [session]
        runner.currentSession = session
        runner.state = .recording(startTime: Date())
        #expect(runner.work(on: .transcription, for: session) == .recording)
        #expect(runner.work(on: .summarization, for: session) == .recording)

        runner.state = .idle
        #expect(runner.work(on: .summarization, for: session) == .savingRecording)
        #expect(runner.work(on: .summarization, for: other) == .none)
    }

    @Test("While the transcript is written, the summary waits for it")
    func transcriptFirst() {
        let runner = PipelineRunner()
        runner.processingItem = item(session, .recording(summarize: true))
        runner.transcribingSession = session
        #expect(runner.work(on: .transcription, for: session) == .running)
        #expect(runner.work(on: .summarization, for: session) == .transcriptFirst)
    }

    @Test("A summary job that waits for a recording to end counts as running")
    func summaryJobBeforeItsStart() {
        let runner = PipelineRunner()
        runner.processingItem = item(session, summarize)
        #expect(runner.work(on: .summarization, for: session) == .running)
        #expect(runner.work(on: .summarization, for: other) == .none)
    }

    @Test("A waiting job counts the one that runs, and belongs to its own stage")
    func waiting() {
        let runner = PipelineRunner()
        runner.processingItem = item(other, transcribe)
        runner.processingQueue = [item(other, summarize), item(session, summarize)]
        #expect(runner.work(on: .summarization, for: session) == .waiting(ahead: 2))
        #expect(runner.work(on: .transcription, for: session) == .none)

        runner.processingQueue = [item(session, transcribe)]
        #expect(runner.work(on: .transcription, for: session) == .waiting(ahead: 1))
        #expect(runner.work(on: .summarization, for: session) == .transcriptFirst)
    }
}
