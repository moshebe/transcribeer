import Foundation
import os
import Testing
import TranscribeerCore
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

    @Test("Cloud, mic diarization on: the mic track gets the local diarizer's labels")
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
            return [DiarSegment(start: 0, end: 10, speaker: "Speaker 1")]
        }

        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        let seen = calls.withLock(\.self)
        #expect(seen.map(\.file) == ["audio.mic.m4a"], "diarizes the microphone track only")
        #expect(seen.first?.count == 4)
        #expect(try Self.transcriptLines(session).map(\.speaker).sorted() == ["Speaker 1", "Them"])
    }

    @Test("Cloud, mic diarization fails: the paid transcript is kept with a neutral label")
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
        #expect(lines.map(\.speaker).sorted() == [DualSourceTranscriber.neutralLabel, "Them"])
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
