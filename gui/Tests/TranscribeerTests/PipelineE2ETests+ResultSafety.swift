import Foundation
import Testing
@testable import TranscribeerApp

/// Pipeline gate for result safety: Re-transcribe and Regenerate replace the
/// previous result only when the new run ends with a non-empty result, keep
/// one previous version to restore, and record a failure on the session.
///
/// In the `PipelineE2ETests` suite, so it runs serialized with the other
/// tests that swap `CloudTranscriptionService.environment`.
extension PipelineE2ETests {
    // MARK: - Re-transcribe

    @Test("Re-transcribe success replaces the transcript and keeps the old one to restore")
    func retranscribeSuccessKeepsPrevious() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let runner = PipelineRunner()
        let result = await runner.transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        #expect(try Self.read(session, "transcript.txt").contains(Self.segmentText))
        #expect(try Self.read(session, "previous/transcript.txt") == Old.transcript)
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.language == "en")
        #expect(detail.transcriptionUsage?.backend == "openai")
        #expect(detail.restorableStages == [.transcription])

        let restored = runner.restorePrevious(.transcription, session: session, config: mock.config)
        #expect(restored.ok)
        #expect(try Self.read(session, "transcript.txt") == Old.transcript)
        let after = SessionManager.sessionDetail(session)
        #expect(after.language == "he", "meta fields come back with the transcript")
        #expect(after.transcriptionUsage?.backend == "whisperkit")
        #expect(try Self.read(session, "previous/transcript.txt").contains(Self.segmentText), "restore is a swap")
    }

    @Test("Restore Previous rebuilds enabled subtitles and removes the other format")
    func restorePreviousSyncsSubtitles() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }
        mock.config.integrations.exportFormats = ["srt", "vtt"]
        // A real session has a run.log from its first run.
        try Data().write(to: session.appendingPathComponent("run.log"))
        let runner = PipelineRunner()
        #expect(await runner.transcribeSession(session, config: mock.config).ok)
        let srt = session.appendingPathComponent("transcript.srt")
        #expect(try Self.read(session, "transcript.srt").contains(Self.segmentText))

        mock.config.integrations.exportFormats = ["vtt"]
        #expect(runner.restorePrevious(.transcription, session: session, config: mock.config).ok)

        #expect(!FileManager.default.fileExists(atPath: srt.path))
        let vtt = try Self.read(session, "transcript.vtt")
        #expect(!vtt.contains(Self.segmentText), "the subtitles follow the restored transcript")
        #expect(try Self.read(session, "run.log").contains("subtitles: removed transcript.srt"))
    }

    @Test("Re-transcribe failure keeps the transcript and records the failure on the session")
    func retranscribeFailureKeepsResult() async throws {
        let mock = try await MockCloud(failFirstTranscriptions: MockCloud.retryPolicy.maxAttempts)
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(!result.ok)
        try Self.expectOldTranscript(session)
        // Read from disk, as after an app restart.
        let failure = try #require(SessionManager.sessionRow(session).lastFailure)
        #expect(failure.stage == .transcription)
        #expect(failure.message.contains("HTTP 503"))
        #expect(SessionManager.sessionDetail(session).lastFailure == failure)
    }

    @Test("Re-transcribe with no text keeps the transcript")
    func retranscribeEmptyKeepsResult() async throws {
        let mock = try await MockCloud(transcription: { .transcription([]) })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.error == PipelineResultError.emptyTranscript.localizedDescription)
        try Self.expectOldTranscript(session)
        #expect(SessionManager.lastFailure(session)?.stage == .transcription)
    }

    @Test("Cancel during re-transcribe keeps the transcript and records no failure")
    func retranscribeCancelKeepsResult() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(transcription: {
            gate.hold()
            return .transcription([(start: 0.5, end: 3, text: Canned.segmentText)])
        })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let runner = PipelineRunner()
        let run = Task { await runner.transcribeSession(session, config: mock.config) }
        await gate.waitForRequest()
        runner.cancelProcessing()
        gate.release()
        let result = await run.value

        #expect(result.error == PipelineRunner.cancelledError)
        try Self.expectOldTranscript(session)
        #expect(SessionManager.lastFailure(session) == nil)
        #expect(!runner.isTranscribing(session))
    }

    // MARK: - Regenerate summary

    @Test("Regenerate success replaces summary and description, keeps both to restore, clears the failure")
    func regenerateSuccessKeepsPrevious() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }
        SessionManager.recordFailure(session, SessionFailure(stage: .summarization, message: "earlier failure"))

        let runner = PipelineRunner()
        let result = await runner.summarizeSession(session, config: mock.config, profile: nil)

        #expect(result.ok, "\(result.error)")
        #expect(try Self.read(session, "summary.md") == Self.summary)
        #expect(try Self.read(session, "description.txt") == Self.description)
        #expect(try Self.read(session, "previous/summary.md") == Old.summary)
        #expect(try Self.read(session, "previous/description.txt") == Old.description)
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.summarizationUsage?.model == "mock-llm")
        #expect(detail.lastFailure == nil, "a later successful run clears the failure")
        #expect(detail.restorableStages == [.summarization])

        #expect(runner.restorePrevious(.summarization, session: session, config: mock.config).ok)
        #expect(try Self.read(session, "summary.md") == Old.summary)
        #expect(try Self.read(session, "description.txt") == Old.description)
        #expect(SessionManager.sessionDetail(session).summarizationUsage == Old.summarizationUsage)
        #expect(try Self.read(session, "previous/summary.md") == Self.summary, "restore is a swap")
    }

    @Test("Regenerate failure keeps the summary and records the failure")
    func regenerateFailureKeepsResult() async throws {
        let mock = try await MockCloud(summary: { .error(500) })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = await PipelineRunner().summarizeSession(session, config: mock.config, profile: nil)

        #expect(!result.ok)
        try Self.expectOldSummary(session)
        let failure = try #require(SessionManager.sessionRow(session).lastFailure)
        #expect(failure.stage == .summarization)
        #expect(failure.message == result.error)
    }

    @Test("An empty LLM reply keeps the summary")
    func regenerateEmptyKeepsResult() async throws {
        let mock = try await MockCloud(summary: { .chatStream("") })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = await PipelineRunner().summarizeSession(session, config: mock.config, profile: nil)

        #expect(result.error == PipelineResultError.emptySummary.localizedDescription)
        try Self.expectOldSummary(session)
        #expect(SessionManager.lastFailure(session)?.stage == .summarization)
    }

    @Test("Cancel while the summary streams keeps the summary")
    func regenerateCancelDuringStreamKeepsResult() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(summary: {
            gate.hold()
            return .chatStream(Canned.summary)
        })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = try await Self.cancelSummary(session, config: mock.config, at: gate)

        #expect(result.error == PipelineRunner.cancelledError)
        try Self.expectOldSummary(session)
        #expect(SessionManager.lastFailure(session) == nil)
    }

    @Test("Cancel during the description call keeps the new summary; the old description is only in previous/")
    func regenerateCancelDuringDescriptionKeepsSummary() async throws {
        let gate = RequestGate()
        var mock = try await MockCloud(description: {
            gate.hold()
            return .chatStream(Canned.description)
        })
        defer { mock.stop() }
        mock.config.outlineEnabled = false
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = try await Self.cancelSummary(session, config: mock.config, at: gate)

        try Self.expectSummaryKeptAfterCancel(session, result: result)
    }

    @Test("Cancel during the outline call keeps the new summary and writes no outline or description")
    func regenerateCancelDuringOutlineKeepsSummary() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(outline: {
            gate.hold()
            return .chatStream(Canned.outline)
        })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = try await Self.cancelSummary(session, config: mock.config, at: gate)

        try Self.expectSummaryKeptAfterCancel(session, result: result)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("outline.json").path))
        #expect(SessionManager.sessionDetail(session).outlineUsage == nil)
    }

    /// A Stop after the summary stream ended: the paid summary is saved and
    /// the run counts as done. The old summary and description are the
    /// previous version; no old description stays next to the new summary.
    static func expectSummaryKeptAfterCancel(_ session: URL, result: PipelineRunner.CLIResult) throws {
        #expect(result.ok, "the summary was saved before the Stop")
        #expect(try read(session, "summary.md") == summary)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("description.txt").path))
        #expect(try read(session, "previous/summary.md") == Old.summary)
        #expect(try read(session, "previous/description.txt") == Old.description)
        #expect(SessionManager.lastFailure(session) == nil)
    }

    @Test("A failed outline never fails the summary: the description call runs and no outline is written")
    func failedOutlineKeepsSummary() async throws {
        let mock = try await MockCloud(outline: { .error(500) })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = await PipelineRunner().summarizeSession(session, config: mock.config, profile: nil)

        #expect(result.ok)
        #expect(try Self.read(session, "summary.md") == Self.summary)
        #expect(try Self.read(session, "description.txt") == Canned.description)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("outline.json").path))
        #expect(SessionManager.lastFailure(session) == nil)
    }

    @Test("A failed description never leaves the old description next to a new summary")
    func regenerateWithoutDescriptionDropsTheOldOne() async throws {
        var mock = try await MockCloud(description: { .error(500) })
        defer { mock.stop() }
        mock.config.outlineEnabled = false
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }

        let result = await PipelineRunner().summarizeSession(session, config: mock.config, profile: nil)

        #expect(result.ok, "the description is best-effort")
        #expect(try Self.read(session, "summary.md") == Self.summary)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("description.txt").path))
        #expect(try Self.read(session, "previous/description.txt") == Old.description)
    }

    @Test("A failed summary of a new recording is recorded on the session")
    func newRecordingSummaryFailureIsRecorded() async throws {
        let mock = try await MockCloud(summary: { .error(500) })
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_single_standup")
        defer { Self.remove(session) }

        let runner = PipelineRunner()
        await runner.processSession(session, config: mock.config, summarize: true)

        #expect(
            runner.state == .done(sessionPath: session.path, outcome: .summaryFailed),
            "the transcript is what matters, but the state must not claim a summary"
        )
        #expect(FileManager.default.fileExists(atPath: session.appendingPathComponent("transcript.txt").path))
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("summary.md").path))
        #expect(SessionManager.sessionRow(session).lastFailure?.stage == .summarization)
    }

    @Test("A gate that sees no request fails at its deadline instead of hanging")
    func gateDeadline() async {
        await withKnownIssue {
            await RequestGate().waitForRequest(deadline: .milliseconds(50))
        }
    }

    // MARK: - Helpers

    /// What the seeded session holds before a run.
    enum Old {
        static let transcript = "[00:01 -> 00:03] You: Old transcript line."
        static let summary = "## Old summary\n- Keep me."
        static let description = "The old one-sentence description."
        static let transcriptionUsage = PipelineUsage(
            backend: "whisperkit",
            model: "openai_whisper-large-v3_turbo",
            inputTokens: nil,
            outputTokens: nil,
            audioSeconds: 12,
            costUSD: nil,
            durationSeconds: 3,
            completedAt: Date(timeIntervalSince1970: 1_800_000_000),
        )
        static let summarizationUsage = PipelineUsage(
            backend: "openai",
            model: "old-model",
            inputTokens: 100,
            outputTokens: 10,
            audioSeconds: nil,
            costUSD: nil,
            durationSeconds: 2,
            completedAt: Date(timeIntervalSince1970: 1_800_000_000),
        )
    }

    /// A session with audio plus a good transcript, summary, description
    /// and their `meta.json` fields.
    static func makeSeededSession() throws -> URL {
        let session = try makeSession(from: "en_single_standup")
        // The same calls as `PipelineRunner.commitTranscript` and `commitSummary`.
        try SessionManager.commitResult(
            .transcription,
            in: session,
            files: ["transcript.txt": Old.transcript],
            meta: ["transcription_meta": Old.transcriptionUsage.dict(), "language": "he"],
        )
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": Old.summary, "description.txt": Old.description],
            meta: ["summarization_meta": Old.summarizationUsage.dict()],
        )
        return session
    }

    static func expectOldTranscript(_ session: URL) throws {
        #expect(try read(session, "transcript.txt") == Old.transcript)
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.language == "he")
        #expect(detail.transcriptionUsage == Old.transcriptionUsage)
        #expect(!SessionManager.hasPrevious(.transcription, in: session))
    }

    static func expectOldSummary(_ session: URL) throws {
        #expect(try read(session, "summary.md") == Old.summary)
        #expect(try read(session, "description.txt") == Old.description)
        #expect(SessionManager.sessionDetail(session).summarizationUsage == Old.summarizationUsage)
        #expect(!SessionManager.hasPrevious(.summarization, in: session))
    }

    /// Start a regenerate, cancel it once `gate` holds a request, and
    /// return the run's result.
    static func cancelSummary(_ session: URL, config: AppConfig, at gate: RequestGate) async throws
        -> PipelineRunner.CLIResult {
        let runner = PipelineRunner()
        let run = Task { await runner.summarizeSession(session, config: config, profile: nil) }
        await gate.waitForRequest()
        runner.cancelProcessing()
        gate.release()
        let result = await run.value
        #expect(!runner.isSummarizing(session))
        return result
    }

    static func read(_ session: URL, _ name: String) throws -> String {
        try String(contentsOf: session.appendingPathComponent(name), encoding: .utf8)
    }

    static func remove(_ session: URL) {
        try? FileManager.default.removeItem(at: session.deletingLastPathComponent())
    }
}

/// Holds a mock request in flight until the test releases it, so the test
/// can cancel a run at a known point without sleeps.
final class RequestGate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let arrivals: AsyncStream<Void>
    private let arrival: AsyncStream<Void>.Continuation

    init() {
        (arrivals, arrival) = AsyncStream.makeStream()
    }

    /// Called on the server queue: report the request, then wait (at most
    /// 60 s, so a broken test can't hang the run, and a busy runner has time).
    func hold() {
        arrival.yield()
        _ = semaphore.wait(timeout: .now() + 60)
    }

    /// Wait until a request is held. Records a test failure and returns
    /// after `deadline` when none arrives, so a broken test fails instead of
    /// hanging the run.
    func waitForRequest(deadline: Duration = .seconds(60), sourceLocation: SourceLocation = #_sourceLocation) async {
        let arrived = await withTaskGroup(of: Bool.self) { group in
            group.addTask { [arrivals] in
                for await _ in arrivals { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !arrived {
            Issue.record("no request reached the mock server within \(deadline)", sourceLocation: sourceLocation)
        }
    }

    func release() {
        semaphore.signal()
    }
}
