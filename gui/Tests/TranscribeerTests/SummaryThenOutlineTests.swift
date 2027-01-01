import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// The summary is saved first; the outline and the description come in a
/// second step and are written only next to the summary and the transcript
/// they belong to. The fake AI runs on the main actor while the second step
/// waits, so it can change the session at that point, as the user or
/// another job would. No request leaves the test.
@MainActor
struct SummaryThenOutlineTests {
    typealias Fake = SessionOutlineWriterTests.FakeAI

    /// `transcript.txt` keeps the labels; `meta.json` names them.
    static let labelled = """
        [00:00 -> 00:06] Speaker 1: First the go-live date, then the support rota.
        [00:06 -> 00:14] Speaker 2: The go-live moves to March.
        [01:30 -> 01:41] Speaker 2: We need one more person on weekends.
        """

    static func makeSession() throws -> URL {
        let session = try SessionResultHistoryTests.makeSession()
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": labelled], meta: [:])
        #expect(SessionManager.setSpeakerNames(session, SpeakerNames(["Speaker 1": "Maya Stone"])))
        return session
    }

    static func config(_ session: URL, outline: Bool = true) -> AppConfig {
        var config = SessionOutlineWriterTests.config(outline: outline)
        config.sessionsDir = session.deletingLastPathComponent().path
        // No Ollama here: a description call alone fails fast.
        config.ollamaHost = "http://127.0.0.1:9"
        return config
    }

    static func job(_ session: URL, config: AppConfig) -> ProcessingJob {
        ProcessingJob(
            item: QueuedSession(session: session, config: config, job: .summarize(profile: nil, overrides: .init())),
            order: 1,
        )
    }

    static func usage(at seconds: TimeInterval) -> PipelineUsage {
        PipelineUsage(
            backend: "ollama",
            model: "test-model",
            inputTokens: 900,
            outputTokens: 120,
            audioSeconds: nil,
            costUSD: 0,
            durationSeconds: 4,
            completedAt: Date(timeIntervalSince1970: seconds),
        )
    }

    /// Commit `summary` as `streamSummary` does, then run the second step.
    static func summarize(
        _ summary: String,
        at seconds: TimeInterval,
        session: URL,
        config: AppConfig,
        fake: Fake,
    ) async throws {
        let runner = PipelineRunner()
        let usage = usage(at: seconds)
        try runner.commitSummary(summary, usage: usage, session: session)
        await runner.finishSummaryExtras(
            summary: summary,
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: job(session, config: config),
            complete: fake.complete,
        )
    }

    static func read(_ session: URL, _ name: String) -> String? {
        SessionResultHistoryTests.read(session, name)
    }

    static func exists(_ session: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: session.appendingPathComponent(name).path)
    }

    // MARK: - Summary first

    @Test("The summary is on disk and done before the outline call; the outline comes after with its usage")
    func summaryFirst() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let config = Self.config(session)
        let job = Self.job(session, config: config)
        runner.jobs.append(job)
        job.phase = .running
        job.isSummarizing = true
        let usage = Self.usage(at: 1_800_000_000)
        try runner.commitSummary("## Summary", usage: usage, session: session)
        job.isSummarizing = false

        struct Seen {
            let summary: String?
            let stage: ProcessingJob.Stage
            let work: StageWork
            let outlining: Bool
        }
        var seen: Seen?
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let complete: SessionOutlineWriter.Complete = { system, user in
            let work = runner.work(on: .summarization, for: session)
            seen = Seen(
                summary: Self.read(session, "summary.md"),
                stage: job.stage,
                work: work,
                outlining: runner.isOutlining(session),
            )
            return try await fake.complete(system, user)
        }
        await runner.finishSummaryExtras(
            summary: "## Summary",
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: job,
            complete: complete,
        )

        #expect(seen?.summary == "## Summary", "the summary is saved before the outline call")
        #expect(seen?.stage == .outline, "the queue says it makes the outline")
        #expect(seen?.work == StageWork.none, "the summary does not look as if it is still written")
        #expect(seen?.outlining == true, "the page says it makes the outline")
        #expect(!runner.isOutlining(session))
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.outline?.status == .fresh)
        #expect(Self.read(session, "description.txt")?.hasPrefix("Maya and Alex") == true)
        #expect(detail.outlineUsage?.inputTokens == 1200, "outline_meta holds the outline call's tokens")
        #expect(detail.outlineUsage?.outputTokens == 300)
        #expect(detail.summarizationUsage == usage, "summarization_meta stays the summary's own")
    }

    @Test("A Stop during the outline call keeps the summary and writes no outline or description")
    func cancelKeepsSummary() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let config = Self.config(session)
        let usage = Self.usage(at: 1_800_000_000)
        try runner.commitSummary("## Summary", usage: usage, session: session)
        await runner.finishSummaryExtras(
            summary: "## Summary",
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: Self.job(session, config: config),
            complete: { _, _ in throw CancellationError() },
        )
        #expect(Self.read(session, "summary.md") == "## Summary")
        #expect(!Self.exists(session, SessionOutline.fileName))
        #expect(!Self.exists(session, "description.txt"))
        #expect(SessionManager.sessionDetail(session).summarizationUsage == usage)
        #expect(SessionManager.lastFailure(session) == nil)
    }

    @Test("A failed outline keeps the summary and records no failure")
    func failureKeepsSummary() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try await Self.summarize(
            "## Summary",
            at: 1_800_000_000,
            session: session,
            config: Self.config(session),
            fake: Fake(reply: nil),
        )
        #expect(Self.read(session, "summary.md") == "## Summary")
        #expect(!Self.exists(session, SessionOutline.fileName))
        #expect(SessionManager.lastFailure(session) == nil)
    }

    // MARK: - Changes while the outline is made

    @Test("An edit while the outline is made stays, with summary_edited_at; the outline is still written")
    func editStays() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let complete: SessionOutlineWriter.Complete = { system, user in
            #expect(runner.saveEditedSummary("## Edited by the user", session: session).ok)
            return try await fake.complete(system, user)
        }
        let config = Self.config(session)
        let usage = Self.usage(at: 1_800_000_000)
        try runner.commitSummary("## Summary", usage: usage, session: session)
        await runner.finishSummaryExtras(
            summary: "## Summary",
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: Self.job(session, config: config),
            complete: complete,
        )
        #expect(Self.read(session, "summary.md") == "## Edited by the user")
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.summaryEditedAt != nil)
        #expect(detail.outline?.status == .fresh)
        #expect(detail.outlineUsage != nil)
    }

    @Test("A new summary saved while the outline is made gets no outline or description from the old run")
    func newSummaryWins() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let newer = Self.usage(at: 1_800_000_100)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let complete: SessionOutlineWriter.Complete = { system, user in
            try runner.commitSummary("## Second summary", usage: newer, session: session)
            return try await fake.complete(system, user)
        }
        let config = Self.config(session)
        let usage = Self.usage(at: 1_800_000_000)
        try runner.commitSummary("## Summary", usage: usage, session: session)
        await runner.finishSummaryExtras(
            summary: "## Summary",
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: Self.job(session, config: config),
            complete: complete,
        )
        #expect(Self.read(session, "summary.md") == "## Second summary")
        #expect(!Self.exists(session, SessionOutline.fileName))
        #expect(!Self.exists(session, "description.txt"))
        #expect(SessionManager.sessionDetail(session).outlineUsage == nil)
    }

    @Test("A new transcript saved while the outline is made gets no outline of the old one")
    func newTranscriptWins() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let complete: SessionOutlineWriter.Complete = { system, user in
            try runner.commitTranscript(
                "[00:00 -> 00:09] Speaker 1: A new transcript.",
                session: session,
                config: AppConfig(),
                startedAt: Date(),
            )
            return try await fake.complete(system, user)
        }
        let config = Self.config(session)
        let usage = Self.usage(at: 1_800_000_000)
        try runner.commitSummary("## Summary", usage: usage, session: session)
        await runner.finishSummaryExtras(
            summary: "## Summary",
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: Self.job(session, config: config),
            complete: complete,
        )
        #expect(!Self.exists(session, SessionOutline.fileName))
        #expect(SessionManager.sessionDetail(session).outlineUsage == nil)
        #expect(Self.read(session, "summary.md") == "## Summary")
    }

    @Test("Restore Previous swaps the summary, its outline and outline_meta together, both ways")
    func restoreSwapsOutline() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let config = Self.config(session)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await Self.summarize("## One", at: 1_800_000_000, session: session, config: config, fake: fake)
        let first = try #require(SessionOutline.load(folder: session)?.outline)
        fake.usage = TokenUsage(inputTokens: 2000, outputTokens: 500)
        try await Self.summarize("## Two", at: 1_800_000_100, session: session, config: config, fake: fake)
        let second = try #require(SessionOutline.load(folder: session)?.outline)
        #expect(first.createdAt != second.createdAt || first == second)

        try SessionManager.restorePrevious(.summarization, in: session)
        var detail = SessionManager.sessionDetail(session)
        #expect(detail.summary == "## One")
        #expect(detail.outline?.outline == first)
        #expect(detail.outlineUsage?.inputTokens == 1200)

        try SessionManager.restorePrevious(.summarization, in: session)
        detail = SessionManager.sessionDetail(session)
        #expect(detail.summary == "## Two")
        #expect(detail.outlineUsage?.inputTokens == 2000)
    }

    // MARK: - What a new summary keeps

    @Test("A new summary moves the old description and a stale outline to previous/; a fresh outline stays")
    func commitDropsOldExtras() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let data = try #require(try? Data(contentsOf: session.appendingPathComponent("transcript.txt")))
        let fresh = SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "b",
            model: "m",
            transcriptSHA256: SessionOutline.sha256(data),
            topics: [.init(title: "T", startSeconds: 0)],
        )
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: [
                "summary.md": "## Old",
                "description.txt": "Old sentence.",
                SessionOutline.fileName: try #require(String(bytes: try fresh.jsonData(), encoding: .utf8)),
            ],
            meta: [
                "summarization_meta": Self.usage(at: 1).dict(),
                SessionManager.outlineUsageKey: Self.usage(at: 1).dict(),
            ],
        )

        try runner.commitSummary("## New", usage: Self.usage(at: 2), session: session)
        #expect(!Self.exists(session, "description.txt"), "the old description describes the old summary")
        #expect(Self.read(session, "previous/description.txt") == "Old sentence.")
        #expect(SessionOutline.load(folder: session)?.outline == fresh, "a fresh outline belongs to the transcript")
        #expect(SessionManager.sessionDetail(session).outlineUsage != nil)

        // A new transcript makes the outline stale: the next summary moves it away.
        try runner.commitTranscript(
            "[00:00 -> 00:04] Speaker 1: Other words.",
            session: session,
            config: AppConfig(),
            startedAt: Date(),
        )
        try runner.commitSummary("## Newer", usage: Self.usage(at: 3), session: session)
        #expect(!Self.exists(session, SessionOutline.fileName))
        #expect(SessionManager.sessionDetail(session).outlineUsage == nil)
        #expect(Self.exists(session, "previous/\(SessionOutline.fileName)"))
    }

    // MARK: - Queue

    @Test("A summary job that only makes the outline does not refuse a new Summarize Again or re-transcribe")
    func outlineStepIsNoDuplicate() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let config = Self.config(session)
        let job = Self.job(session, config: config)
        runner.jobs.append(job)
        let again = QueuedSession(session: session, config: config, job: .summarize(profile: nil, overrides: .init()))
        #expect(runner.duplicateJob(of: again) != nil, "while the summary streams, it is a duplicate")
        job.stage = .outline
        #expect(runner.duplicateJob(of: again) == nil, "after the summary is saved, it waits instead")
        let backfill = QueuedSession(session: session, config: config, job: .outline)
        runner.jobs[0] = ProcessingJob(item: backfill, order: 1)
        #expect(runner.duplicateJob(of: backfill) != nil, "two outline jobs of one session stay duplicates")
    }

    // MARK: - Speaker names and the hash

    @Test("The AI gets the names; the outline keeps the hash of transcript.txt; a rename keeps it fresh")
    func namesAndHash() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await Self.summarize(
            "## Summary",
            at: 1_800_000_000,
            session: session,
            config: Self.config(session),
            fake: fake,
        )
        let sent = try #require(fake.calls.first?.user)
        #expect(sent.contains("Maya Stone: First the go-live date"), "owners come out as real names")
        #expect(!sent.contains("Speaker 1:"))
        let data = try #require(try? Data(contentsOf: session.appendingPathComponent("transcript.txt")))
        let loaded = try #require(SessionOutline.load(folder: session))
        #expect(loaded.outline.transcriptSHA256 == SessionOutline.sha256(data))
        #expect(loaded.status == .fresh)

        #expect(SessionManager.setSpeakerNames(session, SpeakerNames(["Speaker 1": "Dana Reed", "Speaker 2": "Sam"])))
        #expect(SessionOutline.load(folder: session)?.status == .fresh, "a rename alone does not make it stale")
        let store = SessionStore(root: session.deletingLastPathComponent())
        let record = try #require(store.list().first)
        #expect(store.outline(of: record)?.status == .fresh, "the MCP reader agrees")
        #expect(store.transcript(of: record)?.contains("Dana Reed:") == true, "and it shows the new names")
    }

    @Test("An outline for an older meeting gets the names too, and keeps the file hash")
    func backfillUsesNames() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let config = Self.config(session)
        let job = ProcessingJob(item: QueuedSession(session: session, config: config, job: .outline), order: 1)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let result = await PipelineRunner().runOutlineJob(job, complete: fake.complete)
        #expect(result.ok)
        #expect(fake.calls.first?.user.contains("Maya Stone: First") == true)
        #expect(SessionOutline.load(folder: session)?.status == .fresh)
        #expect(SessionManager.sessionDetail(session).outlineUsage?.outputTokens == 300)
    }
}
