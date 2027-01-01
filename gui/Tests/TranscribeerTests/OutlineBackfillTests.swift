import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Outlines for older sessions: which sessions need one, the estimate shown
/// before anything starts, the queued job and Stop. The AI is a fake.
@MainActor
struct OutlineBackfillTests {
    /// A sessions folder with a fresh outline, a stale one, none, and a
    /// session with no transcript.
    static func makeSessions() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-backfill-\(UUID().uuidString)", isDirectory: true)
        let transcript = SessionOutlineWriterTests.transcript
        for (id, hash) in [("fresh", SessionOutline.sha256(transcript)), ("stale", "old"), ("none", nil)] {
            let folder = root.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try transcript.write(to: folder.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
            if let hash {
                let outline = SessionOutline(createdAt: Date(), backend: "", model: "", transcriptSHA256: hash)
                try outline.jsonData().write(to: folder.appendingPathComponent(SessionOutline.fileName))
            }
        }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("audio-only", isDirectory: true),
            withIntermediateDirectories: true,
        )
        return root
    }

    @Test("Sessions with a transcript and no outline or a stale one need an outline")
    func candidates() throws {
        let root = try Self.makeSessions()
        defer { try? FileManager.default.removeItem(at: root) }
        let found = OutlineBackfill.candidates(sessionsDir: root.path)
        #expect(Set(found.map(\.folder.lastPathComponent)) == ["stale", "none"])
        #expect(found.allSatisfy { $0.transcriptTokens > 0 })
    }

    @Test("Token estimate: about 4 characters a token in English, 2 in Hebrew, plus prompt and output")
    func estimate() {
        #expect(OutlineBackfill.estimatedTokens(String(repeating: "a", count: 400)) == 100)
        #expect(OutlineBackfill.estimatedTokens(String(repeating: "ש", count: 400)) == 200)
        let candidates = [
            OutlineBackfill.Candidate(folder: URL(fileURLWithPath: "/a"), transcriptTokens: 1_000),
            OutlineBackfill.Candidate(folder: URL(fileURLWithPath: "/b"), transcriptTokens: 3_000),
        ]
        let estimate = OutlineBackfill.estimate(candidates)
        #expect(estimate == .init(count: 2, inputTokens: 4_000 + 2 * OutlineBackfill.promptTokens, outputTokens: 1_600))
    }

    @Test("Cost text: a price for an API model, the plan's limit and no price for a subscription, none for Ollama")
    func costText() {
        let estimate = OutlineBackfill.Estimate(count: 10, inputTokens: 1_000_000, outputTokens: 10_000)
        let api = OutlineBackfill.costText(estimate, backend: .openai, model: "gpt-4o-mini")
        #expect(api.contains("1,000,000 input tokens"))
        #expect(api.contains("$0.16"))
        let plan = OutlineBackfill.costText(estimate, backend: .claudeSubscription, model: "sonnet")
        #expect(plan.contains("limit of your Claude plan"))
        #expect(!plan.contains("$"))
        let local = OutlineBackfill.costText(estimate, backend: .ollama, model: "llama3")
        #expect(local.contains("no cost"))
        #expect(!local.contains("$"))
        let unknown = OutlineBackfill.costText(estimate, backend: .openai, model: "some-new-model")
        #expect(unknown.contains("not known"))
    }

    @Test("Settings text")
    func settingsText() {
        #expect(OutlineSettingsText.help.contains("about doubles the input tokens"))
        #expect(OutlineSettingsText.confirmTitle(count: 1) == "Make an outline for 1 meeting?")
        #expect(OutlineSettingsText.missing(0) == "Every meeting has an outline")
        #expect(OutlineSettingsText.missing(3) == "3 meetings without an outline")
    }

    @Test("Outline jobs go through the queue once per session, and Stop removes them")
    func queueAndStop() throws {
        let root = try Self.makeSessions()
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = PipelineRunner()
        // Hold the jobs: a recording in progress keeps local work waiting,
        // and the default Ollama lane is local.
        var config = SessionOutlineWriterTests.config()
        config.sessionsDir = root.path
        let folders = ["stale", "none"].map { root.appendingPathComponent($0) }
        runner.state = .recording(startTime: Date())
        #expect(runner.enqueueOutlines(folders, config: config) == 2)
        #expect(runner.enqueueOutlines(folders, config: config) == 0, "a second click queues nothing again")
        #expect(runner.outlineJobCount == 2)
        runner.stopOutlineJobs()
        #expect(runner.outlineJobCount == 0)
    }

    @Test("An outline job writes outline.json only; the summary and its previous version stay")
    func jobWritesOutline() async throws {
        let root = try Self.makeSessions()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = root.appendingPathComponent("none")
        try "S1".write(to: session.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        var config = SessionOutlineWriterTests.config()
        config.sessionsDir = root.path
        let job = ProcessingJob(item: QueuedSession(session: session, config: config, job: .outline), order: 1)
        #expect(job.stage == .outline)
        let fake = SessionOutlineWriterTests.FakeAI(reply: SessionOutlineWriterTests.reply)

        let result = await PipelineRunner().runOutlineJob(job, complete: fake.complete)
        #expect(result.ok)
        let loaded = try #require(SessionOutline.load(folder: session))
        #expect(loaded.status == .fresh)
        #expect(loaded.outline.topics.count == 2)
        #expect(SessionResultHistoryTests.read(session, "summary.md") == "S1")
        #expect(SessionResultHistoryTests.read(session, "description.txt")?.hasPrefix("Maya and Alex") == true)
        #expect(!SessionManager.hasPrevious(.summarization, in: session))

        fake.reply = "not json"
        let failed = await PipelineRunner().runOutlineJob(job, complete: fake.complete)
        #expect(!failed.ok)
        #expect(SessionOutline.load(folder: session)?.outline.topics.count == 2, "a failure keeps the outline")
        #expect(SessionManager.lastFailure(session) == nil, "an outline failure is not a summary failure")
    }
}
