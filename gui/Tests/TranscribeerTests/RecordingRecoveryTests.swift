import AVFoundation
import Foundation
import Testing
@testable import TranscribeerApp

/// Tests for keeping and recovering recordings that a crash, quit or logout
/// interrupted before the mix wrote `audio.m4a`.
struct RecordingRecoveryTests {
    // MARK: - Helpers

    private static let old = Date().addingTimeInterval(-300)

    private static func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A session folder with files of the given byte sizes.
    /// A session folder with files of the given byte sizes, each last
    /// modified at `modified` (default: `startedAt`, so the files are quiet).
    private static func makeSession(
        in parent: URL,
        files: [String: Int],
        startedAt: Date = old,
        modified: Date? = nil,
    ) throws -> URL {
        let dir = parent.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, size) in files {
            try Data(count: size).write(to: dir.appendingPathComponent(name))
        }
        try AudioFixtures.setModified(dir, to: modified ?? startedAt)
        SessionManager.writeMeta(dir, ["startedAt": SessionManager.isoFormatter.string(from: startedAt)])
        return dir
    }

    private static let format: AVAudioFormat? = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000,
        channels: 1,
        interleaved: false,
    )

    /// Write `seconds` of a tone to a CAF the way `SourceTrackWriter` does,
    /// and copy the file byte for byte to `copyURL` before it is closed: the
    /// state a crash leaves on disk. Returns the frames written.
    private static func writeCutOffCAF(at copyURL: URL, seconds: Int) throws -> Int64 {
        let liveURL = copyURL.deletingLastPathComponent()
            .appendingPathComponent("live-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: liveURL) }
        let format = try #require(format)
        let file = try AVAudioFile(
            forWriting: liveURL,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false,
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<4_800 {
            samples[index] = sin(Float(index) * 0.05) * 0.3
        }
        for _ in 0..<(seconds * 10) {
            try file.write(from: buffer)
        }
        try withExtendedLifetime(file) {
            try FileManager.default.copyItem(at: liveURL, to: copyURL)
        }
        return Int64(seconds * 48_000)
    }

    private static func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    // MARK: - isAbandoned

    struct AbandonedCase: CustomTestStringConvertible, Sendable {
        let label: String
        let files: [String: Int]
        let age: TimeInterval
        var modifiedAge: TimeInterval?
        let abandoned: Bool
        var testDescription: String { label }
    }

    @Test("isAbandoned keeps interrupted recordings, sweeps flicker", arguments: [
        AbandonedCase(label: "tiny CAF", files: ["audio.sys.caf": 4_096], age: 300, abandoned: true),
        AbandonedCase(label: "2 MB CAF", files: ["audio.mic.caf": 2_000_000], age: 300, abandoned: false),
        AbandonedCase(
            label: "m4a present",
            files: ["audio.m4a": 10, "audio.mic.caf": 10],
            age: 300,
            abandoned: false,
        ),
        AbandonedCase(label: "transcript present", files: ["transcript.txt": 10], age: 300, abandoned: false),
        AbandonedCase(label: "too young", files: ["audio.sys.caf": 4_096], age: 5, abandoned: false),
        // Finding 1: a small CAF that is still being written (another app
        // instance records now) is never trashed, whatever its size.
        AbandonedCase(
            label: "tiny CAF written now",
            files: ["audio.sys.caf": 4_096],
            age: 300,
            modifiedAge: 10,
            abandoned: false,
        ),
        AbandonedCase(
            label: "tiny CAF quiet for the full period",
            files: ["audio.sys.caf": 4_096],
            age: 300,
            modifiedAge: 130,
            abandoned: true,
        ),
    ])
    func isAbandoned(_ testCase: AbandonedCase) throws {
        let parent = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(
            in: parent,
            files: testCase.files,
            startedAt: Date().addingTimeInterval(-testCase.age),
            modified: testCase.modifiedAge.map { Date().addingTimeInterval(-$0) },
        )
        #expect(SessionManager.isAbandoned(sessionDir: dir) == testCase.abandoned)
    }

    @Test("Launch sweep does not trash an interrupted recording")
    func sweepKeepsLargeCapture() throws {
        let parent = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let keep = try Self.makeSession(in: parent, files: ["audio.mic.caf": 2_000_000])
        let flicker = try Self.makeSession(in: parent, files: ["audio.mic.caf": 4_096])

        let trashed = SessionManager.gcAbandonedSessions(sessionsDir: parent.path)

        #expect(trashed.map(\.lastPathComponent) == [flicker.lastPathComponent])
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }

    // MARK: - needsRecovery

    struct RecoveryCase: CustomTestStringConvertible, Sendable {
        let label: String
        let files: [String: Int]
        let age: TimeInterval
        var modifiedAge: TimeInterval?
        /// Files modified at another age than the rest.
        var recentFiles: [String: TimeInterval] = [:]
        let needsRecovery: Bool
        var testDescription: String { label }
    }

    @Test("needsRecovery", arguments: [
        RecoveryCase(label: "large mic CAF", files: ["audio.mic.caf": 2_000_000], age: 300, needsRecovery: true),
        RecoveryCase(label: "large sys CAF", files: ["audio.sys.caf": 2_000_000], age: 300, needsRecovery: true),
        RecoveryCase(
            label: "m4a present",
            files: ["audio.mic.caf": 2_000_000, "audio.m4a": 10],
            age: 300,
            needsRecovery: false,
        ),
        RecoveryCase(
            label: "wav present",
            files: ["audio.mic.caf": 2_000_000, "audio.wav": 10],
            age: 300,
            needsRecovery: false,
        ),
        RecoveryCase(label: "tiny CAF", files: ["audio.mic.caf": 4_096], age: 300, needsRecovery: false),
        RecoveryCase(label: "recording now", files: ["audio.mic.caf": 2_000_000], age: 5, needsRecovery: false),
        RecoveryCase(label: "empty", files: [:], age: 300, needsRecovery: false),
        // Finding 1: started long ago, but a CAF is still being written.
        RecoveryCase(
            label: "live CAF in another instance",
            files: ["audio.mic.caf": 2_000_000, "audio.sys.caf": 2_000_000],
            age: 300,
            recentFiles: ["audio.sys.caf": 5],
            needsRecovery: false,
        ),
        RecoveryCase(
            label: "CAF quiet for less than the period",
            files: ["audio.mic.caf": 2_000_000],
            age: 300,
            modifiedAge: 100,
            needsRecovery: false,
        ),
        // Finding 2: a mix in progress writes the partial file.
        RecoveryCase(
            label: "mix in progress",
            files: ["audio.mic.caf": 2_000_000, RecordingRecovery.partialMixName: 5_000],
            age: 300,
            recentFiles: [RecordingRecovery.partialMixName: 1],
            needsRecovery: false,
        ),
        // Finding 2: a mix killed by a quit leaves a quiet partial file and
        // no audio.m4a. It does not count as finished audio.
        RecoveryCase(
            label: "partial mix left by a killed mix",
            files: ["audio.mic.caf": 2_000_000, RecordingRecovery.partialMixName: 5_000],
            age: 300,
            needsRecovery: true,
        ),
    ])
    func needsRecovery(_ testCase: RecoveryCase) throws {
        let parent = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(
            in: parent,
            files: testCase.files,
            startedAt: Date().addingTimeInterval(-testCase.age),
            modified: testCase.modifiedAge.map { Date().addingTimeInterval(-$0) },
        )
        for (name, age) in testCase.recentFiles {
            try AudioFixtures.setModified(dir.appendingPathComponent(name), to: Date().addingTimeInterval(-age))
        }
        #expect(RecordingRecovery.needsRecovery(dir: dir) == testCase.needsRecovery)
    }

    @Test("A missing sessions folder gives no candidates")
    func missingSessionsDir() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-missing-\(UUID().uuidString)")
        #expect(RecordingRecovery.candidates(sessionsDir: missing.path).isEmpty)
    }

    // MARK: - Recovery

    @Test("A CAF cut off mid-write is recovered to its full length, without timing.json")
    func recoversCutOffCAF() throws {
        let parent = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent, files: [:])
        let frames = try Self.writeCutOffCAF(at: dir.appendingPathComponent("audio.mic.caf"), seconds: 20)
        let sysFrames = try Self.writeCutOffCAF(at: dir.appendingPathComponent("audio.sys.caf"), seconds: 18)
        #expect(RecordingRecovery.candidates(sessionsDir: parent.path).isEmpty, "just written: still live")
        try AudioFixtures.setModified(dir, to: Self.old)

        let candidates = RecordingRecovery.candidates(sessionsDir: parent.path)
        #expect(candidates.map(\.lastPathComponent) == [dir.lastPathComponent])
        let recovered = RecordingRecovery.recoverAll([dir])

        #expect(recovered == [dir])
        let mixed = dir.appendingPathComponent("audio.m4a")
        let expected = Double(max(frames, sysFrames)) / 48_000
        #expect(abs(try Self.duration(of: mixed) - expected) < 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("timing.json").path))
        #expect(!FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(RecordingRecovery.partialMixName).path,
        ))
        // Sidecars are kept; sidecar maintenance handles them later.
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.caf").path))
        #expect(!SessionManager.isAbandoned(sessionDir: dir))
        #expect(!RecordingRecovery.needsRecovery(dir: dir))
    }

    @Test("Only one source on disk is mixed alone, and a stale partial mix is replaced")
    func recoversSingleSource() throws {
        let parent = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(
            in: parent,
            files: [RecordingRecovery.partialMixName: 1_000],
        )
        let frames = try Self.writeCutOffCAF(at: dir.appendingPathComponent("audio.sys.caf"), seconds: 12)

        try RecordingRecovery.recover(sessionDir: dir)

        let mixed = dir.appendingPathComponent("audio.m4a")
        #expect(abs(try Self.duration(of: mixed) - Double(frames) / 48_000) < 1)
        #expect(!FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(RecordingRecovery.partialMixName).path,
        ))
    }

    @Test("A failed mix keeps the sidecars and writes no audio.m4a")
    func failedRecoveryKeepsFiles() throws {
        let parent = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent, files: ["audio.mic.caf": 2_000_000])

        #expect(RecordingRecovery.recoverAll([dir]).isEmpty)

        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.caf").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.m4a").path))
        #expect(!SessionManager.isAbandoned(sessionDir: dir))
        #expect(RecordingRecovery.needsRecovery(dir: dir))
    }

    // MARK: - Notification

    @Test("Recovery notice text")
    func noticeText() {
        let one = NotificationManager.recoveredContent(count: 1, sessionName: "Standup")
        #expect(one.title == "Recovered 1 recording after an unexpected quit")
        #expect(one.body.hasPrefix("Standup. "))
        #expect(one.body.contains("Transcribe"))

        let many = NotificationManager.recoveredContent(count: 3, sessionName: nil)
        #expect(many.title == "Recovered 3 recordings after an unexpected quit")
        #expect(!many.body.contains("Standup"))
    }
}
