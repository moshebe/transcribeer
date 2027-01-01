import Foundation
import os
import Testing
import TranscribeerCore
import TranscribeerSessions
@testable import TranscribeerApp

/// Pipeline gate for speaker labels on the cloud path: the microphone is
/// "You" only in a call, and mic diarization works as on the local path.
///
/// In the `PipelineE2ETests` suite, so it runs serialized with the other
/// tests that swap `CloudTranscriptionService.environment`.
extension PipelineE2ETests {
    @Test("Cloud, microphone only (a meeting in a room): lines are not called You")
    func cloudMicOnlyIsNeutral() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeMicOnlySession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        let lines = try Self.transcriptLines(session)
        #expect(lines.map(\.speaker) == ["Speaker"])
        #expect(lines.first?.text == Self.segmentText)
    }

    @Test("Cloud call, mic diarization on, two voices at the mic: the local diarizer's labels")
    func cloudMicDiarization() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        mock.config.numSpeakers = 4
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let calls = OSAllocatedUnfairLock(initialState: [(file: String, count: Int?)]())
        let original = CloudTranscriptionCoordinator.diarize
        defer { CloudTranscriptionCoordinator.diarize = original }
        CloudTranscriptionCoordinator.diarize = { url, count in
            calls.withLock { $0.append((file: url.lastPathComponent, count: count)) }
            // The mock's segment is 0.5–3 s: "Speaker 1" holds it, "Speaker 0" speaks later.
            return [
                DiarSegment(start: 0, end: 5, speaker: "Speaker 1"),
                DiarSegment(start: 5, end: 10, speaker: "Speaker 0"),
            ]
        }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        let seen = calls.withLock(\.self)
        #expect(seen.map(\.file) == ["audio.mic.m4a"], "diarizes the microphone track only")
        #expect(seen.first?.count == 4)
        #expect(try Self.transcriptLines(session).map(\.speaker).sorted() == ["Speaker 1", "Them"])
    }

    @Test("Cloud call, mic diarization on, one voice at the mic: You and Them as before")
    func cloudSingleVoiceCallKeepsYou() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let original = CloudTranscriptionCoordinator.diarize
        defer { CloudTranscriptionCoordinator.diarize = original }
        CloudTranscriptionCoordinator.diarize = { _, _ in [DiarSegment(start: 0, end: 10, speaker: "Speaker 0")] }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        #expect(try Self.transcriptLines(session).map(\.speaker) == ["You", "Them"])
    }

    @Test("Cloud call, mic diarization fails: the paid transcript is kept, labelled as with the setting off")
    func cloudDiarizationFailureKeepsTranscript() async throws {
        var mock = try await MockCloud()
        defer { mock.stop() }
        mock.config.audio.diarizeMicMultiuser = true
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let original = CloudTranscriptionCoordinator.diarize
        defer { CloudTranscriptionCoordinator.diarize = original }
        CloudTranscriptionCoordinator.diarize = { _, _ in throw DiarizerBroke() }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        let lines = try Self.transcriptLines(session)
        #expect(lines.map(\.speaker) == ["You", "Them"])
        #expect(lines.allSatisfy { $0.text == Self.segmentText })
    }

    // MARK: - Helpers

    private struct DiarizerBroke: Error {}

    /// The two-source fixture without its system audio track.
    static func makeMicOnlySession() throws -> URL {
        let session = try makeSession(from: "en_two_source_call")
        try FileManager.default.removeItem(at: session.appendingPathComponent("audio.sys.m4a"))
        return session
    }

    /// Speaker and text of each line of `transcript.txt`.
    static func transcriptLines(_ session: URL) throws -> [(speaker: String, text: String)] {
        let transcript = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        return TranscriptFormatter.parse(transcript).map { (speaker: $0.speaker, text: $0.text) }
    }
}

// MARK: - segments.json

extension PipelineE2ETests {
    @Test("A transcription saves segments.json: source, times and text of each segment, before joining")
    func transcriptionSavesSegments() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        let file = try #require(SessionSegments.read(session))
        #expect(file.version == SessionSegments.currentVersion)
        #expect(Set(file.segments.map(\.source)) == [.mic, .sys])
        #expect(file.segments.allSatisfy { $0.text == Self.segmentText })
        #expect(file.segments.allSatisfy { $0.end > $0.start })
    }

    @Test("A second transcription moves segments.json into the previous version with the transcript")
    func segmentsFollowPreviousVersion() async throws {
        let mock = try await MockCloud()
        defer { mock.stop() }
        let session = try Self.makeMicOnlySession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()

        #expect(await runner.transcribeSession(session, config: mock.config).ok)
        let first = try #require(SessionSegments.read(session))
        #expect(await runner.transcribeSession(session, config: mock.config).ok)

        let previous = SessionManager.previousDir(session)
        #expect(SessionSegments.read(previous) == first)
        #expect(SessionSegments.read(session) != nil)
    }
}
