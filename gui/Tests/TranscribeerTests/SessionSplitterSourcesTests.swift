import AVFoundation
import CaptureCore
import Foundation
import Testing
import TranscribeerCore
import TranscribeerSessions
@testable import TranscribeerApp

/// A split cuts the microphone and system recordings too, so a later
/// re-transcribe or Fix Speakers of one half never reaches the other half.
/// The audio is the two-source speech fixture of `make e2e`.
@MainActor
struct SessionSplitterSourcesTests {
    private static let fixture = E2EPaths.fixtures.appendingPathComponent("en_two_source_call")
    private static let micEpoch = 1_766_000_000.0
    /// Both halves may be this much longer than asked: an AAC cut ends on a whole packet.
    private static let tolerance = 0.15

    // MARK: - Compressed sources (audio.mic.m4a, audio.sys.m4a)

    @Test("Split cuts audio.mic.m4a and audio.sys.m4a and writes timing.json for each half")
    func cutsCompressedSources() async throws {
        let (sessionsDir, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: sessionsDir) }
        let micSeconds = try AudioFixtures.duration(of: session.appendingPathComponent("audio.mic.m4a"))
        let sysSeconds = try AudioFixtures.duration(of: session.appendingPathComponent("audio.sys.m4a"))

        let second = try await SessionSplitter.split(
            session: session, at: 6, sessionsDir: sessionsDir.path, exportFormats: [],
        )

        // The system audio started 0.25 s after the microphone (fixture timing.json).
        try expectDuration(session, "audio.mic.m4a", 6)
        try expectDuration(session, "audio.sys.m4a", 5.75)
        try expectDuration(second, "audio.mic.m4a", micSeconds - 6)
        try expectDuration(second, "audio.sys.m4a", sysSeconds - 5.75)
        try expectNoSourceLongerThanItsHalf(session)
        try expectNoSourceLongerThanItsHalf(second)

        let first = try TimingMetadata.read(from: session.appendingPathComponent("timing.json"))
        #expect(first.micStartEpoch == Self.micEpoch)
        #expect(first.sysStartEpoch == Self.micEpoch + 0.25)
        let timing = try TimingMetadata.read(from: second.appendingPathComponent("timing.json"))
        #expect(timing.micStartEpoch == Self.micEpoch + 6)
        #expect(timing.sysStartEpoch == Self.micEpoch + 6)
        #expect(timing.sysDeclaredSampleRate == 48_000)

        // Re-transcribe and Fix Speakers use the cut files of each half.
        for dir in [session, second] {
            #expect(SourceAudioFiles.preferredURL(in: dir, source: .mic) != nil)
            #expect(SourceAudioFiles.preferredURL(in: dir, source: .sys) != nil)
        }
    }

    // MARK: - Raw sources (audio.mic.caf, audio.sys.caf)

    @Test("Split cuts the CAF recordings sample for sample; a later source goes to the second half")
    func cutsRawSources() async throws {
        let (sessionsDir, session) = try makeSession(sysDelay: 8)
        defer { try? FileManager.default.removeItem(at: sessionsDir) }
        // A system recording that starts 8 s late ends with the meeting.
        let meeting = try AudioFixtures.duration(of: session.appendingPathComponent("audio.m4a"))
        for (source, seconds) in [("mic", meeting), ("sys", meeting - 8)] {
            let m4a = session.appendingPathComponent("audio.\(source).m4a")
            try decodeToCAF(m4a, session.appendingPathComponent("audio.\(source).caf"), seconds: seconds)
            try FileManager.default.removeItem(at: m4a)
        }
        let micCAF = try AVAudioFile(forReading: session.appendingPathComponent("audio.mic.caf"))
        let micFrames = micCAF.length
        let rate = micCAF.fileFormat.sampleRate
        let sysFrames = try AVAudioFile(forReading: session.appendingPathComponent("audio.sys.caf")).length

        let second = try await SessionSplitter.split(
            session: session, at: 6, sessionsDir: sessionsDir.path, exportFormats: [],
        )

        let leftMic = try AVAudioFile(forReading: session.appendingPathComponent("audio.mic.caf"))
        let rightMic = try AVAudioFile(forReading: second.appendingPathComponent("audio.mic.caf"))
        #expect(leftMic.length == Int64(6 * rate))
        #expect(leftMic.length + rightMic.length == micFrames, "no sample is lost or doubled")
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("audio.sys.caf").path),
                "the system audio starts at 8 s: nothing of it is before the split")
        let rightSys = try AVAudioFile(forReading: second.appendingPathComponent("audio.sys.caf"))
        #expect(rightSys.length == sysFrames)
        let secondHalf = try AudioFixtures.duration(of: second.appendingPathComponent("audio.m4a"))
        #expect(2 + Double(rightSys.length) / rightSys.fileFormat.sampleRate <= secondHalf + Self.tolerance,
                "the system audio ends with the second half")
        try expectNoSourceLongerThanItsHalf(session)
        try expectNoSourceLongerThanItsHalf(second)

        let timing = try TimingMetadata.read(from: second.appendingPathComponent("timing.json"))
        #expect(timing.micStartEpoch == Self.micEpoch + 6)
        #expect(timing.sysStartEpoch == Self.micEpoch + 8, "the system audio keeps its own start")
        let offsets = DualSourceTranscriber.streamOffsets(.init(
            micStartEpoch: timing.micStartEpoch, sysStartEpoch: timing.sysStartEpoch,
        ))
        #expect(offsets.mic == 0)
        #expect(offsets.sys == 2, "the system audio starts 2 s into the second half")
    }

    // MARK: - Failure

    @Test("A cut that fails changes nothing and says which file")
    func failedCutChangesNothing() async throws {
        let (sessionsDir, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: sessionsDir) }
        try Data(repeating: 7, count: 4_096).write(to: session.appendingPathComponent("audio.sys.m4a"))
        let before = try snapshot(session)
        let foldersBefore = try FileManager.default.contentsOfDirectory(atPath: sessionsDir.path)

        await #expect {
            _ = try await SessionSplitter.split(
                session: session, at: 6, sessionsDir: sessionsDir.path, exportFormats: [],
            )
        } throws: { error in
            error.localizedDescription.contains("audio.sys.m4a")
        }

        #expect(try snapshot(session) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sessionsDir.path) == foldersBefore)
    }

    // MARK: - Context of the second half

    @Test("The second half keeps tags, calendar event, participants, people edits, speaker names and language")
    func secondHalfKeepsContext() async throws {
        let (sessionsDir, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: sessionsDir) }
        var meta = SessionManager.readMeta(session)
        meta[SessionTags.tagsKey] = ["Customer", "Planning"]
        meta[SessionTags.sourcesKey] = ["customer": "rule"]
        meta[SessionTags.removedKey] = ["Team sync"]
        meta[SessionManager.calendarEventKey] = ["title": "Roadmap review", "matched_at": "user"]
        meta[SessionManager.calendarInSummaryKey] = false
        meta["participants"] = [["name": "Avery Lane"], ["name": "Sam Ortiz"]]
        meta[SessionPeople.editsKey] = ["added": ["Kim Rivera"]]
        meta[SpeakerNames.metaKey] = ["Speaker 1": "Avery Lane"]
        meta["language"] = "en"
        meta["detected_language"] = "en"
        SessionManager.writeMeta(session, meta)

        let second = try await SessionSplitter.split(
            session: session, at: 6, sessionsDir: sessionsDir.path, exportFormats: [],
        )

        let first = SessionManager.readMeta(session)
        let copied = SessionManager.readMeta(second)
        let keys = [
            SessionTags.tagsKey, SessionTags.sourcesKey, SessionTags.removedKey,
            SessionManager.calendarEventKey, SessionManager.calendarInSummaryKey, "participants",
            SessionPeople.editsKey, SpeakerNames.metaKey, "language", "detected_language",
        ]
        for key in keys {
            let want = try #require(first[key], "the first half keeps \(key)")
            let got = try #require(copied[key], "the second half gets \(key)")
            #expect(NSDictionary(dictionary: [key: got]) == NSDictionary(dictionary: [key: want]), "\(key)")
        }
        #expect(copied["name"] as? String == "Planning call (Part 2)")
    }

    // MARK: - Helpers

    /// A session folder with the fixture's audio, timing and a transcript.
    /// `sysDelay` moves the start of the system audio in `timing.json`.
    private func makeSession(sysDelay: Double = 0.25) throws -> (sessionsDir: URL, session: URL) {
        let sessionsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-split-sources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let session = sessionsDir.appendingPathComponent("2026-03-02-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        for name in ["audio.m4a", "audio.mic.m4a", "audio.sys.m4a"] {
            try FileManager.default.copyItem(
                at: Self.fixture.appendingPathComponent(name), to: session.appendingPathComponent(name),
            )
        }
        try TimingMetadata(
            micStartEpoch: Self.micEpoch,
            sysStartEpoch: Self.micEpoch + sysDelay,
            sysDeclaredSampleRate: 48_000,
            sysEffectiveSampleRate: 48_000,
        ).write(to: session.appendingPathComponent("timing.json"))
        let transcript = "[00:00 -> 00:05] You: first part\n[00:07 -> 00:12] Them: second part\n"
        try transcript.write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        SessionManager.writeMeta(session, ["name": "Planning call", "startedAt": "2026-03-02T10:00:00Z"])
        return (sessionsDir, session)
    }

    private func expectDuration(
        _ dir: URL,
        _ name: String,
        _ seconds: Double,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) throws {
        let actual = try AudioFixtures.duration(of: dir.appendingPathComponent(name))
        #expect(
            actual >= seconds - Self.tolerance && actual <= seconds + Self.tolerance,
            "\(name) is \(actual) s, want \(seconds) s",
            sourceLocation: sourceLocation,
        )
    }

    /// No microphone or system recording is longer than the half's audio.m4a.
    private func expectNoSourceLongerThanItsHalf(
        _ dir: URL,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) throws {
        let half = try AudioFixtures.duration(of: dir.appendingPathComponent("audio.m4a"))
        for name in ["audio.mic.m4a", "audio.sys.m4a", "audio.mic.caf", "audio.sys.caf"] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let seconds = try AudioFixtures.duration(of: url)
            #expect(seconds <= half + Self.tolerance, "\(name) is \(seconds) s, the half \(half) s",
                    sourceLocation: sourceLocation)
        }
    }

    /// Decode the first `seconds` of an AAC file to a PCM CAF, like the raw
    /// files of a recording.
    private func decodeToCAF(_ source: URL, _ target: URL, seconds: Double) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let output = try AVAudioFile(
            forWriting: target,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false,
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        let end = min(input.length, AVAudioFramePosition(seconds * format.sampleRate))
        while input.framePosition < end {
            try input.read(into: buffer, frameCount: AVAudioFrameCount(min(16_000, end - input.framePosition)))
            try output.write(from: buffer)
        }
    }

    /// Name and content of every file in `dir`.
    private func snapshot(_ dir: URL) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, try Data(contentsOf: dir.appendingPathComponent(name)))
        })
    }
}
