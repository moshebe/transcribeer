import Foundation
import Testing
@testable import TranscribeerApp

/// Queue actions (Run next, Remove) and the words the Queue screen shows.
@MainActor
struct QueueScreenTests {
    private let transcribe = QueuedSession.Job.transcribe(languageOverride: nil, backendOverride: nil)

    private func session(_ name: String) -> URL {
        URL(fileURLWithPath: "/tmp/queue-screen-\(name)")
    }

    @Test("Run next moves a waiting job to the front")
    func runNext() throws {
        let runner = PipelineRunner()
        for name in ["a", "b", "c"] {
            runner.enqueueProcessing(QueuedSession(session: session(name), config: AppConfig(), job: transcribe))
        }
        let third = try #require(runner.waitingJobs.last)

        runner.runNext(third)

        #expect(runner.waitingJobs.map(\.session) == [session("c"), session("a"), session("b")])
        #expect(runner.queuePosition(of: session("c")) == 1)
        // Take every job out before the scheduler's next turn starts one.
        for job in runner.waitingJobs { runner.remove(job) }
        #expect(!runner.isProcessingActive)
    }

    @Test("Run next on a summary takes its waiting transcript along, first")
    func runNextKeepsTranscriptFirst() throws {
        let runner = PipelineRunner()
        let summarize = QueuedSession.Job.summarize(profile: nil, overrides: .init())
        runner.enqueueProcessing(QueuedSession(session: session("a"), config: AppConfig(), job: transcribe))
        runner.enqueueProcessing(QueuedSession(session: session("b"), config: AppConfig(), job: transcribe))
        runner.enqueueProcessing(QueuedSession(session: session("b"), config: AppConfig(), job: summarize))

        runner.runNext(try #require(runner.waitingJobs.last))

        #expect(runner.waitingJobs.map(\.session) == [session("b"), session("b"), session("a")])
        #expect(runner.waitingJobs.map(\.item.job.kind) == [.transcribe, .summarize, .transcribe])
        for job in runner.waitingJobs { runner.remove(job) }
    }

    @Test("Remove takes one waiting job out and reports it cancelled")
    func removeOne() {
        let runner = PipelineRunner()
        var results: [String] = []
        runner.enqueueProcessing(QueuedSession(session: session("a"), config: AppConfig(), job: transcribe) { result in
            results.append(result.error)
        })
        runner.enqueueProcessing(QueuedSession(session: session("b"), config: AppConfig(), job: transcribe))

        if let first = runner.waitingJobs.first { runner.remove(first) }

        #expect(results == [PipelineRunner.cancelledError])
        #expect(runner.waitingJobs.map(\.session) == [session("b")])
        for job in runner.waitingJobs { runner.remove(job) }
    }

    @Test("Cancel on a waiting job removes it")
    func cancelWaiting() {
        let runner = PipelineRunner()
        runner.enqueueProcessing(QueuedSession(session: session("a"), config: AppConfig(), job: transcribe))
        if let job = runner.waitingJobs.first { runner.cancel(job) }
        #expect(!runner.isProcessingActive)
    }

    @Test("A job's lane follows its own backend override")
    func laneFollowsOverride() {
        let item = QueuedSession(
            session: session("a"),
            config: AppConfig(),
            job: .transcribe(languageOverride: nil, backendOverride: "openai"),
        )
        #expect(ProcessingJob(item: item, order: 0).lane == .apiTranscription)
        var overrides = PipelineRunner.SummarizeOverrides()
        overrides.backend = "claude_subscription"
        let job = QueuedSession.Job.summarize(profile: nil, overrides: overrides)
        let summary = QueuedSession(session: session("a"), config: AppConfig(), job: job)
        #expect(ProcessingJob(item: summary, order: 0).lane == .subscriptionSummary)
    }

    // MARK: - Words

    @Test("Why a job waits")
    func waitingText() {
        #expect(QueueText.waiting(stage: .transcription, lane: .apiTranscription, reason: .laneFull)
            == "Transcription. Starts when a place is free.")
        #expect(QueueText.waiting(stage: .transcription, lane: .local, reason: .recording)
            == "Transcription on this Mac. Starts when the recording ends.")
        #expect(QueueText.waiting(stage: .summary, lane: .apiSummary, reason: .sessionBusy)
            == "Summary. Starts when its transcript is ready.")
        #expect(QueueText.waiting(stage: .transcription, lane: .apiTranscription, reason: .sessionBusy)
            == "Transcription. Starts when the other job for this meeting ends.")
    }

    @Test("What a running job does")
    func runningText() {
        #expect(QueueText.running(stage: .transcription, transcription: .openai, summary: .ollama)
            == "Transcribing with OpenAI")
        #expect(QueueText.running(stage: .summary, transcription: .openai, summary: .claudeSubscription)
            == "Summarizing with Claude")
        #expect(QueueText.running(stage: .transcription, transcription: .whisperkit, summary: .ollama)
            == "Transcribing with WhisperKit on this Mac")
    }

    @Test("The header names the limits of the services in Settings")
    func limitsLine() {
        let limits = ConcurrencyLimits()
        #expect(QueueText.limitsLine(limits, transcription: .openai, summary: .claudeSubscription)
            == "At once: up to 2 transcriptions with OpenAI and 2 summaries with Claude.")
        #expect(QueueText.limitsLine(limits, transcription: .tinyasr, summary: .openai)
            == "At once: up to 1 transcription with TinyASR on this Mac and 3 summaries with OpenAI.")
        #expect(QueueText.limitsLine(limits, transcription: .whisperkit, summary: .ollama)
            == "This Mac runs one job at a time.")
    }

    @Test("Several jobs show one status line")
    func oneStatusLine() {
        let line = MenuStatusLine.forState(.transcribing, progress: 0.4, summary: "Processing 3 meetings")
        #expect(line?.title == "Processing 3 meetings")
        #expect(MenuStatusLine.forState(.transcribing, progress: 0.4)?.title == "Transcribing… 40%")
        let recording = AppState.recording(startTime: Date())
        #expect(MenuStatusLine.forState(recording, progress: nil, summary: "Processing 2 meetings") == nil)
    }
}
