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

    /// A job in the runner's list; `started` jobs hold a place in their lane.
    private func job(
        _ session: URL,
        _ job: QueuedSession.Job,
        started: Bool = false,
        order: Int = 0,
    ) -> ProcessingJob {
        let job = ProcessingJob(item: item(session, job), order: order)
        if started { job.grantPlace() }
        return job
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
        let recording = job(session, .recording(summarize: true), started: true)
        recording.isTranscribing = true
        runner.jobs = [recording]
        #expect(runner.work(on: .transcription, for: session) == .running)
        #expect(runner.work(on: .summarization, for: session) == .transcriptFirst)
    }

    @Test("A summary job that waits for a recording to end counts as running")
    func summaryJobBeforeItsStart() {
        let runner = PipelineRunner()
        runner.jobs = [job(session, summarize, started: true)]
        #expect(runner.work(on: .summarization, for: session) == .running)
        #expect(runner.work(on: .summarization, for: other) == .none)
    }

    @Test("A summary between stages says that it waits for a place")
    func summaryBetweenStages() {
        let runner = PipelineRunner()
        let recording = job(session, .recording(summarize: true), started: true)
        recording.stage = .summary
        recording.phase = .betweenStages
        runner.jobs = [recording]
        #expect(runner.work(on: .summarization, for: session) == .waitingForPlace)
        #expect(runner.work(on: .transcription, for: session) == .none)
    }

    @Test("A waiting job counts the one that runs, and belongs to its own stage")
    func waiting() {
        let runner = PipelineRunner()
        runner.jobs = [
            job(other, transcribe, started: true, order: 1),
            job(other, summarize, order: 2),
            job(session, summarize, order: 3),
        ]
        #expect(runner.work(on: .summarization, for: session) == .waiting(ahead: 2))
        #expect(runner.work(on: .transcription, for: session) == .none)

        runner.jobs = [job(other, transcribe, started: true, order: 1), job(session, transcribe, order: 2)]
        #expect(runner.work(on: .transcription, for: session) == .waiting(ahead: 1))
        #expect(runner.work(on: .summarization, for: session) == .transcriptFirst)
    }

    @Test("A recording job that reached its summary no longer shows the transcript as running")
    func recordingJobInItsSummary() {
        let runner = PipelineRunner()
        let recording = job(session, .recording(summarize: true), started: true)
        recording.stage = .summary
        runner.jobs = [recording]
        #expect(runner.work(on: .transcription, for: session) == .none)
        #expect(runner.work(on: .summarization, for: session) == .running)
    }

    @Test("Two sessions that run at once each show their own stage and text")
    func twoSessionsAtOnce() {
        let runner = PipelineRunner()
        let transcribing = job(session, transcribe, started: true, order: 1)
        let summarizing = job(other, summarize, started: true, order: 2)
        summarizing.liveSummary = "summary of b"
        transcribing.transcription.progress = 0.4
        runner.jobs = [transcribing, summarizing]

        #expect(runner.work(on: .transcription, for: session) == .running)
        #expect(runner.work(on: .summarization, for: session) == .transcriptFirst)
        #expect(runner.work(on: .transcription, for: other) == .none)
        #expect(runner.work(on: .summarization, for: other) == .running)
        #expect(runner.liveSummary(for: session).isEmpty)
        #expect(runner.liveSummary(for: other) == "summary of b")
        #expect(runner.transcriptionRun(for: session)?.progress == 0.4)
        #expect(runner.transcriptionRun(for: other)?.progress == nil)
    }
}
