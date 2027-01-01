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
