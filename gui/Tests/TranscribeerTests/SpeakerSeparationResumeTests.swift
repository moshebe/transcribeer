import Foundation
import Testing
import struct TranscribeerCore.DiarSegment
import TranscribeerSessions
@testable import TranscribeerApp

/// Work left by a quit or a crash (`pending-speakers.json`): the next start
/// separates the speakers and writes the planned summary. Fake diarizer,
/// no network.
@MainActor
struct SpeakerSeparationResumeTests {
    static let saved = "[00:00 -> 00:10] Speaker: one two three four five six seven eight nine ten"
    static let segments = SessionSegments(segments: [
        .init(source: .mic, start: 0, end: 5, text: "one two three four five"),
        .init(source: .mic, start: 5, end: 10, text: "six seven eight nine ten"),
    ])

    /// A sessions folder with one session saved before its speakers were separated.
    static func makeSession(pending: PendingSpeakerSeparation?) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("separation-resume-\(UUID().uuidString)", isDirectory: true)
        let session = root.appendingPathComponent("2026-11-20-0900", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: session.appendingPathComponent("audio.mic.caf"))
        try Data("audio".utf8).write(to: session.appendingPathComponent("audio.m4a"))
        try saved.write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try segments.encoded().write(
            to: session.appendingPathComponent(SessionSegments.fileName), atomically: true, encoding: .utf8,
        )
        try Data("{}".utf8).write(to: session.appendingPathComponent("meta.json"))
        if let pending {
            try pending.encoded().write(
                to: PendingSpeakerSeparation.url(in: session), atomically: true, encoding: .utf8,
            )
        }
        return session
    }

    static func pending(for text: String = saved, summarize: Bool = false, separated: Bool = false)
        -> PendingSpeakerSeparation {
        PendingSpeakerSeparation(
            transcriptSHA256: PendingSpeakerSeparation.digest(text),
            summarize: summarize,
            promptProfile: nil,
            namesBefore: nil,
            namesSaved: [:],
            separated: separated,
        )
    }

    static func runner() -> PipelineRunner {
        let runner = PipelineRunner()
        runner.speakerDiarize = { _, _ in
            [DiarSegment(start: 0, end: 5, speaker: "Speaker 0"), DiarSegment(start: 5, end: 10, speaker: "Speaker 1")]
        }
        return runner
    }

    static func speakers(_ session: URL) throws -> [String] {
        let text = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        return TranscriptParser.parse(text).map(\.speaker)
    }

    @Test("The next start separates the speakers of a transcript saved before a quit")
    func resumesSeparation() async throws {
        let session = try Self.makeSession(pending: Self.pending())
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.runner()

        let queued = await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: AppConfig(),
        )
        #expect(queued.map(\.lastPathComponent) == [session.lastPathComponent])
        #expect(runner.jobs.first?.stage == .separation)
        for _ in 0..<6_000 where !runner.jobs.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(runner.jobs.isEmpty)
        #expect(try Self.speakers(session) == ["Speaker 0", "Speaker 1"])
        #expect(PendingSpeakerSeparation.read(session) == nil)
        #expect(!SessionManager.hasPrevious(.transcription, in: session))
    }

    @Test("A file for another transcript is removed and nothing is queued")
    func oldFileIsRemoved() async throws {
        let session = try Self.makeSession(pending: Self.pending(for: "another text"))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.runner()

        let queued = await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: AppConfig(),
        )

        #expect(queued.isEmpty)
        #expect(runner.jobs.isEmpty)
        #expect(PendingSpeakerSeparation.read(session) == nil)
        #expect(try Self.speakers(session) == ["Speaker"])
    }

    @Test("Separated, with a planned summary: the summary is queued")
    func resumesSummaryOnly() async throws {
        let session = try Self.makeSession(pending: Self.pending(summarize: true, separated: true))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.runner()
        // A summary on this Mac waits for the recording: the job never starts.
        runner.state = .recording(startTime: Date())
        defer { runner.state = .idle }
        var config = AppConfig()
        config.llmBackend = LLMBackend.ollama.rawValue

        let queued = await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: config,
        )

        #expect(queued.count == 1)
        let job = try #require(runner.jobs.first)
        guard case .summarize = job.item.job else {
            Issue.record("expected a summary job")
            return
        }
        runner.cancel(job)
        #expect(PendingSpeakerSeparation.read(session) == nil)
    }

    @Test("A session in use is not queued twice")
    func skipsSessionInUse() async throws {
        let session = try Self.makeSession(pending: Self.pending())
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.runner()
        runner.recordingLaneSessions.insert(session)

        let queued = await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: AppConfig(),
        )

        #expect(queued.isEmpty)
        #expect(PendingSpeakerSeparation.read(session) != nil, "kept for the next start")
    }

    @Test("A resumed summary that did not run yet keeps the file; taking it out of the queue drops the plan")
    func waitingResumeKeepsFile() async throws {
        let session = try Self.makeSession(pending: Self.pending(summarize: true, separated: true))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.runner()
        runner.state = .recording(startTime: Date())
        defer { runner.state = .idle }
        var config = AppConfig()
        config.llmBackend = LLMBackend.ollama.rawValue

        await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: config,
        )

        let job = try #require(runner.jobs.first)
        #expect(job.item.resumesPlannedSummary)
        #expect(PendingSpeakerSeparation.read(session)?.summarize == true, "a second quit still finds the plan")
        runner.remove(job)
        #expect(PendingSpeakerSeparation.read(session) == nil, "the user stopped it")
    }

    @Test("The next start never writes a summary over one that exists, edited or not", arguments: [false, true])
    func resumeKeepsExistingSummary(edited: Bool) async throws {
        let session = try Self.makeSession(pending: Self.pending(summarize: true, separated: true))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try SessionManager.commitResult(.summarization, in: session, files: ["summary.md": "## Kept"], meta: [:])
        if edited { try SessionManager.saveEditedSummary("## Kept, edited", in: session) }
        let runner = Self.runner()

        let queued = await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: AppConfig(),
        )

        #expect(queued.isEmpty)
        #expect(PendingSpeakerSeparation.read(session) == nil)
        let summary = try String(contentsOf: session.appendingPathComponent("summary.md"), encoding: .utf8)
        #expect(summary == (edited ? "## Kept, edited" : "## Kept"))
    }

    @Test("With a summary on disk, a left separation still runs, but without the summary")
    func resumeSeparationWithoutSummary() async throws {
        let session = try Self.makeSession(pending: Self.pending(summarize: true))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try SessionManager.commitResult(.summarization, in: session, files: ["summary.md": "## Kept"], meta: [:])
        let runner = Self.runner()
        runner.state = .recording(startTime: Date())
        defer { runner.state = .idle }

        await runner.resumePendingSpeakerSeparations(
            sessionsDir: session.deletingLastPathComponent().path, config: AppConfig(),
        )

        let job = try #require(runner.jobs.first)
        guard case .separateSpeakers(summarize: false) = job.item.job else {
            Issue.record("expected the separation alone, got \(job.item.job)")
            return
        }
        let left = try #require(PendingSpeakerSeparation.read(session))
        #expect(!left.summarize && !left.separated)
    }

    @Test("A resumed summary job whose plan is gone when it starts pays for nothing")
    func resumedSummaryRechecksPlan() async throws {
        let session = try Self.makeSession(pending: nil)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        var config = AppConfig()
        config.llmBackend = LLMBackend.ollama.rawValue
        // No Ollama here: a summary call would fail and record a failure.
        config.ollamaHost = "http://127.0.0.1:9"
        var item = QueuedSession(session: session, config: config, job: .summarize(profile: nil, overrides: .init()))
        item.resumesPlannedSummary = true

        let result = await Self.runner().runSummarizeJob(
            ProcessingJob(item: item, order: 1), profile: nil, overrides: .init(),
        )

        #expect(result.ok)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("summary.md").path))
        #expect(SessionManager.lastFailure(session) == nil)
    }

    @Test("Without separation, a planned summary is saved with the transcript; without a plan no file stays")
    func transcriptSavesPlannedSummary() throws {
        let session = try Self.makeSession(pending: Self.pending(summarize: true))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.runner()
        let text = "[00:00 -> 00:04] You: A planned summary."

        let planned = try runner.commitTranscript(
            text, session: session, config: AppConfig(), startedAt: Date(), summarize: true, promptProfile: "standup",
        )

        let pending = try #require(PendingSpeakerSeparation.read(session))
        #expect(planned == pending)
        #expect(pending.separated && pending.summarize && pending.belongs(to: text))
        #expect(pending.promptProfile == "standup")

        try runner.commitTranscript(text + " Again.", session: session, config: AppConfig(), startedAt: Date())
        #expect(PendingSpeakerSeparation.read(session) == nil, "an old plan never stays with a new transcript")
    }

    @Test("A new summary removes the plan in its own step and keeps a left separation")
    func summaryCommitRemovesPlan() throws {
        let session = try Self.makeSession(pending: Self.pending(summarize: true, separated: true))
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let usage = SummaryEditTests.usage(at: 1_800_000_000)
        try Self.runner().commitSummary("## Summary", usage: usage, session: session)
        #expect(PendingSpeakerSeparation.read(session) == nil)

        try Self.pending(summarize: true).encoded()
            .write(to: PendingSpeakerSeparation.url(in: session), atomically: true, encoding: .utf8)
        try Self.runner().commitSummary("## Summary 2", usage: usage, session: session)
        let left = try #require(PendingSpeakerSeparation.read(session))
        #expect(!left.summarize && !left.separated, "the separation is still left")
    }

    @Test("A file written before this change still reads", arguments: [true, false])
    func oldFileReads(separated: Bool) throws {
        let json = """
            {
              "names_saved" : { "Them" : "Ron" },
              "prompt_profile" : "standup",
              "separated" : \(separated),
              "summarize" : true,
              "transcript_sha256" : "\(PendingSpeakerSeparation.digest(Self.saved))"
            }
            """
        let pending = try JSONDecoder().decode(PendingSpeakerSeparation.self, from: Data(json.utf8))
        #expect(pending.separated == separated)
        #expect(pending.summarize)
        #expect(pending.promptProfile == "standup")
        #expect(pending.belongs(to: Self.saved))
        #expect(pending.withoutSummary == (separated ? nil : {
            var left = pending
            left.summarize = false
            return left
        }()))
    }

    // MARK: - Pieces

    @Test("An in-place commit leaves the previous version and writes the side file in the same step")
    func inPlaceCommit() throws {
        let session = try Self.makeSession(pending: nil)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "first"], meta: [:])
        #expect(SessionManager.hasPrevious(.transcription, in: session))
        let previous = SessionManager.previousDir(session).appendingPathComponent("transcript.txt")

        try SessionManager.commitResult(
            .transcription,
            in: session,
            files: ["transcript.txt": "second"],
            meta: [:],
            asNewVersion: false,
            sideFiles: ["side.json": "{}"],
        )

        #expect(try String(contentsOf: previous, encoding: .utf8) == Self.saved)
        let current = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        #expect(current == "second")
        #expect(FileManager.default.fileExists(atPath: session.appendingPathComponent("side.json").path))
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("segments.json").path))
    }

    @Test("The file reads back as it was written")
    func fileRoundTrip() throws {
        var pending = Self.pending(summarize: true)
        pending.promptProfile = "standup"
        pending.namesBefore = ["Speaker 0": "Dana"]
        let decoded = try JSONDecoder().decode(
            PendingSpeakerSeparation.self, from: Data(pending.encoded().utf8),
        )
        #expect(decoded == pending)
        #expect(pending.belongs(to: Self.saved))
        #expect(!pending.belongs(to: Self.saved + " "))
    }

    @Test("The queue and the page say what the separation does")
    func words() {
        let item = QueuedSession(
            session: URL(fileURLWithPath: "/tmp/s"), config: AppConfig(), job: .separateSpeakers(summarize: true),
        )
        let job = ProcessingJob(item: item, order: 1)
        #expect(job.stage == .separation)
        #expect(job.lane == .local)
        #expect(job.plansSummary)
        #expect(QueueText.running(stage: .separation, transcription: .openai, summary: .openai)
            == "Separating speakers on this Mac")
        #expect(QueueText.waiting(stage: .separation, lane: .local, reason: .recording)
            == "Speaker separation on this Mac. Starts when the recording ends.")
        let message = SessionDetailLogic.message(.init(
            stage: .summarization, work: .speakersFirst, failure: nil, canRun: false, canTranscribe: false,
        ))
        #expect(message.title == "The summary comes after the speakers")
    }
}
