import Foundation
import Testing
import struct TranscribeerCore.DiarSegment
import enum TranscribeerCore.SpeakerFix
import TranscribeerSessions
@testable import TranscribeerApp

/// "Fix Speakers" as a queued job with a fake diarizer: the old transcript
/// becomes the previous version, subtitles are made again, speaker names of
/// labels that are gone are dropped, and the summary is never started.
@MainActor
@Suite(.serialized)
struct FixSpeakersJobTests {
    static let oldRoom = """
    [00:00 -> 00:10] You: one two three four five six seven eight nine ten
    [00:10 -> 00:20] You: alpha beta gamma delta epsilon zeta eta theta iota kappa
    """

    /// A session with a microphone file (any bytes: the fake diarizer never reads it).
    static func makeSession(transcript: String = oldRoom, summary: Bool = false) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fix-speakers-\(UUID().uuidString)", isDirectory: true)
        let session = root.appendingPathComponent("2026-11-20-0900", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: session.appendingPathComponent("audio.mic.caf"))
        try Data("audio".utf8).write(to: session.appendingPathComponent("audio.m4a"))
        try transcript.write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        if summary {
            try "## Summary".write(to: session.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        }
        try Data("{}".utf8).write(to: session.appendingPathComponent("meta.json"))
        return session
    }

    static func withDiarizer<T>(
        _ voices: [(Double, Double, String)],
        _ body: () async throws -> T,
    ) async rethrows -> T {
        let original = PipelineRunner.speakerFixDiarize
        defer { PipelineRunner.speakerFixDiarize = original }
        PipelineRunner.speakerFixDiarize = { _, _ in voices.map { DiarSegment(start: $0.0, end: $0.1, speaker: $0.2) } }
        return try await body()
    }

    static func speakers(_ session: URL) throws -> [String] {
        let text = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        return TranscriptParser.parse(text).map(\.speaker)
    }

    @Test("An old room meeting: lines split by voice, the old transcript is the previous version")
    func fixesOldMeeting() async throws {
        let session = try Self.makeSession(summary: true)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        var config = AppConfig()
        config.integrations.exportFormats = ["srt"]
        let runner = PipelineRunner()

        let result = try await Self.withDiarizer([(0, 5, "Speaker 0"), (5, 15, "Speaker 1"), (15, 20, "Speaker 0")]) {
            await runner.fixSpeakers(session, config: config)
        }

        #expect(result.ok, "\(result.error)")
        #expect(try Self.speakers(session) == ["Speaker 0", "Speaker 1", "Speaker 0"])
        #expect(SessionManager.hasPrevious(.transcription, in: session))
        let srt = try String(contentsOf: session.appendingPathComponent("transcript.srt"), encoding: .utf8)
        #expect(srt.contains("Speaker 1"), "subtitles are made again")
        #expect(runner.isSummaryOutdated(session), "offers Summarize Again…")
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("segments.json").path))
        #expect(runner.jobs.isEmpty, "no summary job was started")

        try SessionManager.restorePrevious(.transcription, in: session)
        #expect(try Self.speakers(session) == ["You", "You"], "Restore Previous brings the old transcript back")
    }

    @Test("With segments.json: labelled again exactly, and segments.json is written again")
    func fixesFromSegments() async throws {
        let transcript = "[00:00 -> 00:10] Speaker: one two three four five six seven eight nine ten"
        let session = try Self.makeSession(transcript: transcript)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let segments = SessionSegments(segments: [
            .init(source: .mic, start: 0, end: 5, text: "one two three four five"),
            .init(source: .mic, start: 5, end: 10, text: "six seven eight nine ten"),
        ])
        try segments.encoded().write(
            to: session.appendingPathComponent(SessionSegments.fileName), atomically: true, encoding: .utf8,
        )

        let result = try await Self.withDiarizer([(0, 5, "Speaker 0"), (5, 10, "Speaker 1")]) {
            await PipelineRunner().fixSpeakers(session, config: AppConfig())
        }

        #expect(result.ok, "\(result.error)")
        #expect(try Self.speakers(session) == ["Speaker 0", "Speaker 1"])
        #expect(SessionSegments.read(session) == segments)
        #expect(SessionSegments.read(SessionManager.previousDir(session)) == segments)
    }

    @Test("Names of labels that are gone are dropped; names of labels that stay are kept")
    func namesFollowLabels() async throws {
        let call = "[00:00 -> 00:10] You: one two three four five six seven eight nine ten\n"
            + "[00:10 -> 00:12] Them: fine thanks"
        let session = try Self.makeSession(transcript: call)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        SessionManager.setSpeakerNames(session, SpeakerNames(["You": "Alex", "Them": "Dana"]))

        let result = try await Self.withDiarizer([(0, 5, "Speaker 0"), (5, 10, "Speaker 1")]) {
            await PipelineRunner().fixSpeakers(session, config: AppConfig())
        }

        #expect(result.ok, "\(result.error)")
        #expect(SessionManager.speakerNames(session).byLabel == ["Them": "Dana"])
    }

    @Test("A diarizer that finds nobody fails and leaves the transcript as it was")
    func noVoicesKeepsTranscript() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let result = try await Self.withDiarizer([]) {
            await PipelineRunner().fixSpeakers(session, config: AppConfig())
        }

        #expect(!result.ok)
        #expect(try Self.speakers(session) == ["You", "You"])
        #expect(!SessionManager.hasPrevious(.transcription, in: session))
    }

    @Test("A session without a microphone file can't be fixed and says why")
    func noMicAudio() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try FileManager.default.removeItem(at: session.appendingPathComponent("audio.mic.caf"))

        let detail = SessionManager.sessionDetail(session)
        #expect(detail.speakerFixUnavailable == .noMicAudio)
        let result = await PipelineRunner().fixSpeakers(session, config: AppConfig())
        #expect(result.error == SpeakerFix.Unavailable.noMicAudio.reason)
    }

    @Test("Stop cancels a running fix and leaves the transcript as it was")
    func stopKeepsTranscript() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let original = PipelineRunner.speakerFixDiarize
        defer { PipelineRunner.speakerFixDiarize = original }
        PipelineRunner.speakerFixDiarize = { _, _ in
            try await Task.sleep(for: .seconds(30))
            return [DiarSegment(start: 0, end: 20, speaker: "Speaker 0")]
        }
        let runner = PipelineRunner()
        let work = Task { await runner.fixSpeakers(session, config: AppConfig()) }
        for _ in 0..<6_000 where !runner.isFixingSpeakers(session) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(runner.isFixingSpeakers(session))
        runner.cancelProcessing(session)

        let result = await work.value
        #expect(result.error == PipelineRunner.cancelledError)
        #expect(try Self.speakers(session) == ["You", "You"])
        #expect(!SessionManager.hasPrevious(.transcription, in: session))
    }

    @Test("The job runs on this Mac and says what it does in the queue")
    func queueLaneAndText() {
        let item = QueuedSession(session: URL(fileURLWithPath: "/tmp/s"), config: AppConfig(), job: .fixSpeakers)
        let job = ProcessingJob(item: item, order: 1)
        #expect(job.stage == .speakers)
        #expect(job.lane == .local)
        #expect(QueueText.running(stage: .speakers, transcription: .openai, summary: .openai)
            == "Fixing speakers on this Mac")
        #expect(QueueText.waiting(stage: .speakers, lane: .local, reason: .recording)
            == "Fix Speakers on this Mac. Starts when the recording ends.")
    }

    @Test("The question before it runs: what, free, this Mac, the risk in an old meeting, how long")
    func confirmationText() {
        let old = SpeakerFixText.message(plan: .lines([]), audioSeconds: 3_480)
        #expect(old.contains("free"))
        #expect(old.contains("on this Mac"))
        #expect(old.contains("wrong person"))
        #expect(old.contains("less than a minute"))
        let exact = SpeakerFixText.message(plan: .segments(SessionSegments(segments: [])), audioSeconds: 60)
        #expect(!exact.contains("wrong person"))
        #expect(SpeakerFixText.duration(audioSeconds: 4 * 3_600) == "about 3 minutes")
    }

    @Test("A meeting split by an older version: audio.m4a is separated, and run.log says so")
    func oldSplitUsesMixedAudio() async throws {
        let (root, session) = try SessionSplitterGuardTests().makeSession(oldSplit: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = "[00:00 -> 00:02] You: one two three\n[00:02 -> 00:04] You: four five six\n"
        try transcript.write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try Data().write(to: session.appendingPathComponent("run.log"))
        let original = PipelineRunner.speakerFixDiarize
        defer { PipelineRunner.speakerFixDiarize = original }
        var separated: URL?
        PipelineRunner.speakerFixDiarize = { url, _ in
            separated = url
            return [
                DiarSegment(start: 0, end: 2, speaker: "Speaker 0"),
                DiarSegment(start: 2, end: 4, speaker: "Speaker 1"),
            ]
        }

        let result = await PipelineRunner().fixSpeakers(session, config: AppConfig())

        #expect(result.ok, "\(result.error)")
        #expect(separated?.lastPathComponent == "audio.m4a")
        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("longer than audio.m4a"))
        #expect(FileManager.default.fileExists(atPath: session.appendingPathComponent("audio.mic.m4a").path))
    }
}
