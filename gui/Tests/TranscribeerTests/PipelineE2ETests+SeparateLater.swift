import Foundation
import os
import Testing
import struct TranscribeerCore.DiarSegment
import TranscribeerSessions
@testable import TranscribeerApp

/// "Separate the voices on the microphone" on the cloud path: the paid
/// transcript is saved at once with one label for the microphone, and the
/// speakers are separated as a second step on this Mac.
///
/// In the `PipelineE2ETests` suite, so it runs serialized with the other
/// tests that swap `CloudTranscriptionService.environment`.
extension PipelineE2ETests {
    /// The diarizer of these tests: "Speaker 1" holds the mock's segment (0.5–3 s).
    static let twoVoices = [
        DiarSegment(start: 0, end: 5, speaker: "Speaker 1"),
        DiarSegment(start: 5, end: 10, speaker: "Speaker 0"),
    ]

    /// A runner with a fake diarizer that counts its calls.
    static func separatingRunner(
        _ voices: [DiarSegment] = twoVoices,
        calls: OSAllocatedUnfairLock<Int> = OSAllocatedUnfairLock(initialState: 0),
    ) -> PipelineRunner {
        let runner = PipelineRunner()
        runner.speakerDiarize = { _, _ in
            calls.withLock { $0 += 1 }
            return voices
        }
        return runner
    }

    static func waitFor(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<6_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    static func speakers(_ session: URL) throws -> [String] {
        try transcriptLines(session).map(\.speaker)
    }

    static func hasFile(_ session: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: session.appendingPathComponent(name).path)
    }

    /// The running job of `session` waits for the recording to separate its speakers.
    static func waitsForRecording(_ runner: PipelineRunner, _ session: URL) async -> Bool {
        await waitFor {
            guard let job = runner.runningJob(for: session) else { return false }
            return job.stage == .separation && job.blockReason == .recording
        }
    }

    @Test("While a recording runs: the transcript is saved at once, the speakers are separated after it")
    func transcriptSavedBeforeSeparation() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let runner = Self.separatingRunner(calls: calls)
        runner.state = .recording(startTime: Date())
        let saved = runner.savedTranscript

        let work = Task { await runner.transcribeSession(session, config: mock.config) }
        #expect(await Self.waitsForRecording(runner, session))

        #expect(try Self.speakers(session) == ["You", "Them"], "saved with one label for the microphone")
        #expect(PendingSpeakerSeparation.read(session) != nil, "the work left is saved with it")
        #expect(calls.withLock(\.self) == 0)
        #expect(runner.savedTranscript != saved, "the page shows the saved transcript now")
        let job = try #require(runner.runningJob(for: session))
        #expect(job.phase == .betweenStages)
        #expect(job.lane == .local)
        #expect(job.transcription.speakerStage == .waitingForRecording)
        #expect(TranscriptionRun.text(for: .waitingForRecording) == "Separating speakers after the recording…")

        runner.state = .idle
        let result = await work.value

        #expect(result.ok, "\(result.error)")
        #expect(calls.withLock(\.self) == 1)
        #expect(try Self.speakers(session).sorted() == ["Speaker 1", "Them"])
        #expect(!SessionManager.hasPrevious(.transcription, in: session), "the user sees one result")
        #expect(PendingSpeakerSeparation.read(session) == nil)
        #expect(runner.jobs.isEmpty)
    }

    @Test("A job that waits for the separation holds no cloud place")
    func waitingSeparationFreesTheCloudLane() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let first = try Self.makeSession(from: "en_two_source_call")
        let second = try Self.makeSession(from: "en_two_source_call")
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        let runner = Self.separatingRunner()
        runner.concurrencyLimits.apiTranscriptions = 1
        runner.state = .recording(startTime: Date())

        let firstWork = Task { await runner.transcribeSession(first, config: mock.config) }
        #expect(await Self.waitsForRecording(runner, first))
        let secondWork = Task { await runner.transcribeSession(second, config: mock.config) }
        #expect(await Self.waitsForRecording(runner, second), "the second transcription ran with a limit of 1")
        #expect(try Self.speakers(second) == ["You", "Them"])

        runner.state = .idle
        #expect(await firstWork.value.ok)
        #expect(await secondWork.value.ok)
        #expect(try Self.speakers(first).sorted() == ["Speaker 1", "Them"])
        #expect(try Self.speakers(second).sorted() == ["Speaker 1", "Them"])
    }

    @Test("A planned summary waits for the separation and gets the separated labels")
    func summaryAfterSeparation() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.separatingRunner()
        runner.state = .recording(startTime: Date())

        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        #expect(await Self.waitsForRecording(runner, session))

        #expect(runner.work(on: .summarization, for: session) == .speakersFirst)
        #expect(PendingSpeakerSeparation.read(session)?.summarize == true, "a quit does not forget the summary")
        #expect(!Self.hasFile(session, "summary.md"))
        #expect(mock.server.requests.allSatisfy { $0.path != "/v1/chat/completions" })

        runner.state = .idle
        await work.value

        #expect(Self.hasFile(session, "summary.md"))
        let chat = try #require(mock.server.requests.first { $0.path == "/v1/chat/completions" })
        #expect(chat.bodyText.contains("Speaker 1"), "the summary reads the separated labels")
        #expect(PendingSpeakerSeparation.read(session) == nil)
    }

    @Test("Stop during the separation keeps the transcript and writes no summary")
    func stopKeepsTranscript() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.separatingRunner()
        runner.state = .recording(startTime: Date())

        let work = Task { await runner.processSession(session, config: mock.config, summarize: true) }
        #expect(await Self.waitsForRecording(runner, session))
        runner.cancelProcessing(session)
        await work.value
        runner.state = .idle

        #expect(try Self.speakers(session) == ["You", "Them"])
        #expect(!Self.hasFile(session, "summary.md"))
        #expect(PendingSpeakerSeparation.read(session) == nil, "the next start does not separate it")
        #expect(!SessionManager.hasPrevious(.transcription, in: session))
        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("speaker separation cancelled"))
    }

    @Test("A failed separation keeps the transcript and the planned summary still runs")
    func failedSeparationKeepsTranscript() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.separatingRunner([])

        await runner.processSession(session, config: mock.config, summarize: true)

        #expect(try Self.speakers(session) == ["You", "Them"])
        #expect(Self.hasFile(session, "summary.md"))
        #expect(PendingSpeakerSeparation.read(session) == nil)
        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("speaker separation failed"))
    }

    @Test("Re-transcribe: the previous version is the old transcript, and its speaker names carry over")
    func retranscribeKeepsOldAsPrevious() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        #expect(await Self.separatingRunner().transcribeSession(session, config: mock.config).ok)
        SessionManager.setSpeakerNames(session, SpeakerNames(["Speaker 1": "Dana", "Them": "Ron"]))
        let old = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)

        // This run numbers the same voice "Speaker 0".
        let renumbered = Self.separatingRunner([
            DiarSegment(start: 0, end: 5, speaker: "Speaker 0"),
            DiarSegment(start: 5, end: 10, speaker: "Speaker 1"),
        ])
        #expect(await renumbered.transcribeSession(session, config: mock.config).ok)

        #expect(try Self.speakers(session).sorted() == ["Speaker 0", "Them"])
        let previous = SessionManager.previousDir(session).appendingPathComponent("transcript.txt")
        #expect(try String(contentsOf: previous, encoding: .utf8) == old, "Restore Previous shows the old result")
        #expect(SessionManager.speakerNames(session).byLabel == ["Speaker 0": "Dana", "Them": "Ron"])
    }

    @Test("A name given while the separation waits stays")
    func nameWhileWaiting() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = Self.separatingRunner()
        runner.state = .recording(startTime: Date())

        let work = Task { await runner.transcribeSession(session, config: mock.config) }
        #expect(await Self.waitsForRecording(runner, session))
        runner.setSpeakerNames(SpeakerNames(["Them": "Ron"]), session: session, config: mock.config)
        runner.state = .idle
        #expect(await work.value.ok)

        #expect(SessionManager.speakerNames(session).byLabel == ["Them": "Ron"])
    }

    @Test("With the setting off: no separation step and no file for it")
    func settingOffHasNoStep() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let calls = OSAllocatedUnfairLock(initialState: 0)

        #expect(await Self.separatingRunner(calls: calls).transcribeSession(session, config: mock.config).ok)

        #expect(calls.withLock(\.self) == 0)
        #expect(try Self.speakers(session) == ["You", "Them"])
        #expect(!Self.hasFile(session, PendingSpeakerSeparation.fileName))
    }
}
