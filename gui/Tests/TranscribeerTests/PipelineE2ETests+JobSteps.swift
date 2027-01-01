import Foundation
import Testing
import struct TranscribeerCore.DiarSegment
@testable import TranscribeerApp

/// The steps of one job (transcript, separation, summary, outline) against a
/// quit or a crash, a Stop, an edit, a re-transcribe and a restore at each
/// step. A quit or a crash is a copy of the session folder at that moment
/// (`crashCopy`): the disk the next start finds. The planned work must
/// survive at every step, and nothing is paid twice.
///
/// In the `PipelineE2ETests` suite: it swaps `CloudTranscriptionService.environment`.
extension PipelineE2ETests {
    // MARK: - Helpers

    /// What the disk holds if the app ended now: a copy of `session` in a
    /// new sessions folder.
    static func crashCopy(_ session: URL) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-crash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let copy = root.appendingPathComponent(session.lastPathComponent, isDirectory: true)
        try FileManager.default.copyItem(at: session, to: copy)
        return copy
    }

    /// The jobs the next start queues for `copy`. A recording holds work on
    /// this Mac (the mock summary is Ollama), so none of them starts.
    static func resumedJobs(_ copy: URL, config: AppConfig) async -> [QueuedSession] {
        let runner = PipelineRunner()
        runner.state = .recording(startTime: Date())
        await runner.resumePendingSpeakerSeparations(sessionsDir: copy.deletingLastPathComponent().path, config: config)
        let items = runner.jobs.map(\.item)
        for job in runner.jobs { runner.remove(job) }
        return items
    }

    static func chatRequests(_ mock: MockCloud) -> Int {
        mock.server.requests.count { $0.path == "/v1/chat/completions" }
    }

    static func isResumedSummary(_ item: QueuedSession?) -> Bool {
        guard let item, case .summarize = item.job else { return false }
        return item.resumesPlannedSummary
    }

    // MARK: - Transcript saved, separation waits

    @Test("Separation waits: a quit keeps the separation and the summary; restore and re-transcribe are refused")
    func stepSeparationWaits() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = Self.separatingRunner()
        runner.state = .recording(startTime: Date())

        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        #expect(await Self.waitsForRecording(runner, session))

        let copy = try Self.crashCopy(session)
        defer { Self.remove(copy) }
        let resumed = await Self.resumedJobs(copy, config: mock.config)
        guard case .separateSpeakers(summarize: true)? = resumed.first?.job else {
            Issue.record("expected the separation with its summary, got \(resumed.map(\.job))")
            return
        }
        #expect(!runner.restorePrevious(.transcription, session: session, config: mock.config).ok)
        let retranscribe = await runner.transcribeSession(session, config: mock.config)
        #expect(!retranscribe.ok)

        runner.state = .idle
        await work.value
        #expect(Self.hasFile(session, "summary.md"))
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
        #expect(Self.chatRequests(mock) == 2, "one summary and one outline call")
    }

    // MARK: - Separation saved, before the summary

    /// Runs a recording job with separation and a planned summary until the
    /// separation is saved and the summary waits: the diarizer starts a
    /// recording, and the Ollama summary waits for it.
    static func runUntilSummaryWaits(_ runner: PipelineRunner, _ session: URL, config: AppConfig) async
        -> Task<Void, Never> {
        runner.speakerDiarize = { [weak runner] _, _ in
            await MainActor.run { runner?.state = .recording(startTime: Date()) }
            return twoVoices
        }
        let work = Task { await runner.processSession(session, config: config, summarize: true) }
        let waits = await waitFor {
            guard let job = runner.runningJob(for: session) else { return false }
            return job.stage == .summary && job.blockReason == .recording
        }
        #expect(waits, "the summary waits after the separation")
        return work
    }

    @Test("Separation saved: a quit keeps the planned summary, the next start queues it once")
    func stepSeparationSavedQuit() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = Self.separatingRunner()
        let work = await Self.runUntilSummaryWaits(runner, session, config: mock.config)

        #expect(try Self.speakers(session).sorted() == ["Speaker 1", "Them"])
        let pending = try #require(PendingSpeakerSeparation.read(session))
        #expect(pending.separated && pending.summarize)
        let copy = try Self.crashCopy(session)
        defer { Self.remove(copy) }
        let resumed = await Self.resumedJobs(copy, config: mock.config)
        #expect(resumed.count == 1)
        #expect(Self.isResumedSummary(resumed.first))
        #expect(!runner.restorePrevious(.transcription, session: session, config: mock.config).ok)

        runner.state = .idle
        await work.value
        #expect(Self.hasFile(session, "summary.md"))
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
    }

    @Test("Separation saved: Stop keeps the transcript, writes no summary and leaves nothing for the next start")
    func stepSeparationSavedStop() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = Self.separatingRunner()
        let work = await Self.runUntilSummaryWaits(runner, session, config: mock.config)

        runner.cancelProcessing(session)
        await work.value
        runner.state = .idle

        #expect(try Self.speakers(session).sorted() == ["Speaker 1", "Them"])
        #expect(!Self.hasFile(session, "summary.md"))
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
        #expect(Self.chatRequests(mock) == 0)
    }

    // MARK: - Summary is written

    @Test("Without separation: a quit while the summary is written keeps the plan; the next start writes it once")
    func stepSummaryWrittenQuit() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(summary: {
            gate.hold()
            return .chatStream(Canned.summary)
        })
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = PipelineRunner()
        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        await gate.waitForRequest()

        let pending = try #require(PendingSpeakerSeparation.read(session), "the planned summary is on disk")
        #expect(pending.separated && pending.summarize)
        let copy = try Self.crashCopy(session)
        defer { Self.remove(copy) }
        gate.release()
        await work.value
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))

        // The next start, with the crash copy.
        let next = try await MockCloud()
        defer { next.stop() }
        let resumer = PipelineRunner()
        let queued = await resumer.resumePendingSpeakerSeparations(
            sessionsDir: copy.deletingLastPathComponent().path, config: next.config,
        )
        #expect(queued.count == 1)
        #expect(await Self.waitFor { resumer.jobs.isEmpty })
        #expect(try Self.read(copy, "summary.md") == Canned.summary)
        #expect(!Self.hasFile(copy, PendingSpeakerSeparation.fileName))
        #expect(Self.chatRequests(next) == 2, "one summary and one outline call")
    }

    @Test("Summary is written: Stop keeps the transcript and leaves nothing for the next start")
    func stepSummaryWrittenStop() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(summary: {
            gate.hold()
            return .chatStream(Canned.summary)
        })
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = PipelineRunner()
        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        await gate.waitForRequest()

        #expect(!runner.restorePrevious(.summarization, session: session, config: mock.config).ok)
        runner.cancelProcessing(session)
        gate.release()
        await work.value

        #expect(Self.hasFile(session, "transcript.txt"))
        #expect(!Self.hasFile(session, "summary.md"))
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
    }

    @Test("A failed planned summary leaves nothing for the next start")
    func stepSummaryFailed() async throws {
        let mock = try await MockCloud(summary: { .error(500) })
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }

        await PipelineRunner().processSession(session, config: mock.config, summarize: true)

        #expect(!Self.hasFile(session, "summary.md"))
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
        #expect(SessionManager.lastFailure(session)?.stage == .summarization)
    }

    // MARK: - Summary saved, outline runs

    @Test("Outline runs: the summary is saved with no plan left; a quit pays for no second summary")
    func stepOutlineQuit() async throws {
        let gate = RequestGate()
        var mock = try await MockCloud(outline: {
            gate.hold()
            return .chatStream(Canned.outline)
        })
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = Self.separatingRunner()
        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        await gate.waitForRequest()

        #expect(try Self.read(session, "summary.md") == Canned.summary)
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName), "removed with the summary")
        let copy = try Self.crashCopy(session)
        defer { Self.remove(copy) }
        #expect(await Self.resumedJobs(copy, config: mock.config).isEmpty)

        // Edit, re-transcribe and restore while the outline is made.
        #expect(runner.saveEditedSummary("## Edited while the outline is made", session: session) == nil)
        let retranscribe = QueuedSession(
            session: session, config: mock.config, job: .transcribe(languageOverride: nil, backendOverride: nil),
        )
        #expect(runner.duplicateJob(of: retranscribe) == nil, "a re-transcribe waits, it is not refused")
        #expect(!runner.restorePrevious(.summarization, session: session, config: mock.config).ok)

        gate.release()
        await work.value
        #expect(try Self.read(session, "summary.md") == "## Edited while the outline is made")
        #expect(SessionManager.sessionDetail(session).outline?.status == .fresh)
        #expect(Self.chatRequests(mock) == 2)
    }

    @Test("Outline runs: Stop keeps the summary and leaves nothing for the next start")
    func stepOutlineStop() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(outline: {
            gate.hold()
            return .chatStream(Canned.outline)
        })
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { Self.remove(session) }
        let runner = PipelineRunner()
        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        await gate.waitForRequest()

        runner.cancelProcessing(session)
        gate.release()
        await work.value

        #expect(try Self.read(session, "summary.md") == Canned.summary)
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
    }

    // MARK: - Edit when a queued summary starts

    @Test("Text typed when a queued summary starts is saved first and becomes the previous version")
    func editSavedBeforeQueuedSummary() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }
        let runner = PipelineRunner()
        let edit = SummaryEditState(center: NotificationCenter())
        edit.delay = .seconds(60)
        let detail = SessionManager.sessionDetail(session)
        edit.start(session: session, text: detail.summary, caret: nil, base: detail.summaryBase)
        runner.setSummaryEditSaver({ edit.saveNow() }, for: session)
        edit.text = detail.summary + "\nTyped just before the summary started."
        edit.textDidChange(save: SummaryEditGate.save(with: runner))

        #expect(await runner.summarizeSession(session, config: mock.config, profile: nil).ok)

        #expect(try Self.read(session, "summary.md") == Canned.summary)
        #expect(try Self.read(session, "previous/summary.md") == edit.text)
        #expect(edit.status == .saved)
        #expect(edit.finish(save: SummaryEditGate.save(with: runner)) == .closed(changed: true))
        #expect(try Self.read(session, "summary.md") == Canned.summary, "the new summary stays")
    }

    @Test("Text typed while a summary is written is never saved over it; the user can put it back")
    func editDuringSummaryIsRefused() async throws {
        let gate = RequestGate()
        let mock = try await MockCloud(summary: {
            gate.hold()
            return .chatStream(Canned.summary)
        })
        defer { mock.stop() }
        let session = try Self.makeSeededSession()
        defer { Self.remove(session) }
        let runner = PipelineRunner()
        let edit = SummaryEditState(center: NotificationCenter())
        edit.delay = .seconds(60)
        let save = SummaryEditGate.save(with: runner)
        let detail = SessionManager.sessionDetail(session)
        edit.start(session: session, text: detail.summary, caret: nil, base: detail.summaryBase)

        let work = Task { await runner.summarizeSession(session, config: mock.config, profile: nil) }
        await gate.waitForRequest()
        edit.text = "My own version."
        edit.textDidChange(save: save)
        #expect(edit.finish(save: save) == .saveFailed, "refused while the summary is written")
        gate.release()
        #expect(await work.value.ok)

        #expect(edit.finish(save: save) == .saveFailed, "another summary is on disk now")
        #expect(edit.summaryReplaced)
        #expect(edit.text == "My own version.")
        #expect(try Self.read(session, "summary.md") == Canned.summary)

        #expect(edit.useText(putBack: SummaryEditGate.putBack(with: runner)))
        #expect(try Self.read(session, "summary.md") == "My own version.")
        #expect(try Self.read(session, "previous/summary.md") == Canned.summary, "the paid summary is kept")
        #expect(edit.finish(save: save) == .closed(changed: true))
    }
}
