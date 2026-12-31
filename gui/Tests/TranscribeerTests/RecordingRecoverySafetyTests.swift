import AVFoundation
import CaptureCore
import Foundation
import Testing
import TranscribeerCore
@testable import TranscribeerApp

/// Data-loss guards around recovery: a live session in another app instance,
/// a mix killed by a quit, short copies, and timing after a crash.
struct RecordingRecoverySafetyTests {
    private static let old = Date().addingTimeInterval(-600)

    private static func makeParent() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-recovery-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeSession(in parent: URL, startedAt: Date = old) throws -> URL {
        let dir = parent.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SessionManager.writeMeta(dir, ["startedAt": SessionManager.isoFormatter.string(from: startedAt)])
        return dir
    }

    private static func exists(_ dir: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    // MARK: - Capture still being written

    struct LiveCase: CustomTestStringConvertible, Sendable {
        let label: String
        let ages: [TimeInterval]
        let live: Bool
        var testDescription: String { label }
    }

    @Test("isCaptureBeingWritten", arguments: [
        LiveCase(label: "no files", ages: [], live: false),
        LiveCase(label: "all quiet", ages: [600, 121], live: false),
        LiveCase(label: "exactly the period", ages: [120], live: false),
        LiveCase(label: "one recent", ages: [600, 119], live: true),
        LiveCase(label: "future date", ages: [-30], live: true),
    ])
    func liveRule(_ testCase: LiveCase) {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let dates = testCase.ages.map { now.addingTimeInterval(-$0) }
        #expect(SessionManager.isCaptureBeingWritten(lastModified: dates, now: now) == testCase.live)
    }

    /// Finding 1: instance B starts while instance A records. A's CAF is open
    /// and written; it started long ago and is over the size threshold.
    @Test("A recording open in another instance is not recovered, trashed or compacted")
    func liveRecordingInAnotherInstance() async throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let live = try Self.makeSession(in: parent)
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false,
        ))
        let writer = try AVAudioFile(
            forWriting: live.appendingPathComponent("audio.mic.caf"),
            settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1],
            commonFormat: .pcmFormatFloat32,
            interleaved: false,
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        for _ in 0..<16 { try writer.write(from: buffer) }

        // A's session in History after an older, finished mix: audio.m4a and
        // a live CAF. Maintenance must not compress or delete it either.
        let liveWithMix = try Self.makeSession(in: parent)
        try AudioFixtures.writeTone(to: liveWithMix.appendingPathComponent("audio.m4a"), seconds: 2)
        try AudioFixtures.writeTone(to: liveWithMix.appendingPathComponent("audio.mic.caf"), seconds: 2)

        #expect(RecordingRecovery.candidates(sessionsDir: parent.path).isEmpty)
        #expect(SessionManager.gcAbandonedSessions(sessionsDir: parent.path).isEmpty)
        let backend = ToneBackend(seconds: 2)
        let report = await SourceSidecarCompressor.maintainHistoricalSessions(
            in: parent,
            service: AudioProcessingService(backends: [backend]),
        )
        #expect(report.compressedFiles == 0 && report.removedFiles == 0)
        #expect(await backend.calls == 0)
        #expect(Self.exists(live, "audio.mic.caf") && !Self.exists(live, "audio.m4a"))
        #expect(Self.exists(liveWithMix, "audio.mic.caf"))

        // Once the writer is quiet for the full period, it is a candidate.
        let later = Date().addingTimeInterval(SessionManager.captureQuietPeriod + 1)
        withExtendedLifetime(writer) {
            let names = RecordingRecovery.candidates(sessionsDir: parent.path, now: later).map(\.lastPathComponent)
            #expect(names == [live.lastPathComponent])
        }
    }

    // MARK: - Killed mix

    /// Finding 2: a quit during the normal mix kills it. The partial file it
    /// leaves is not audio, and the next launch finishes the session.
    @Test("A mix killed half way is not finished audio, and launch recovery finishes it")
    func killedMixIsRecovered() throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent)
        try AudioFixtures.writeTone(to: dir.appendingPathComponent("audio.mic.caf"), seconds: 30)
        try AudioFixtures.writeTone(to: dir.appendingPathComponent("audio.sys.caf"), seconds: 30)
        // Half an AAC file without its index, as a killed writer leaves it.
        let full = parent.appendingPathComponent("full.m4a")
        try AudioFixtures.writeTone(to: full, seconds: 30)
        let bytes = try Data(contentsOf: full)
        try bytes.prefix(bytes.count / 2).write(to: dir.appendingPathComponent(RecordingRecovery.partialMixName))
        try AudioFixtures.setModified(dir, to: Self.old)

        #expect(SessionManager.audioURL(in: dir) == nil)
        let names = RecordingRecovery.candidates(sessionsDir: parent.path).map(\.lastPathComponent)
        #expect(names == [dir.lastPathComponent])
        #expect(RecordingRecovery.recoverAll([dir]) == [dir])

        #expect(abs(try AudioFixtures.duration(of: dir.appendingPathComponent("audio.m4a")) - 30) < 1)
        #expect(!Self.exists(dir, RecordingRecovery.partialMixName))
        #expect(Self.exists(dir, "audio.mic.caf") && Self.exists(dir, "audio.sys.caf"))
    }

    /// Finding 2: the normal mix after Stop never writes `audio.m4a` until it
    /// is complete, so a kill at any point leaves a recovery candidate.
    @Test("The normal mix writes to the partial name and renames when complete")
    func normalMixIsAtomic() throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent)
        try AudioFixtures.writeTone(to: dir.appendingPathComponent("audio.mic.caf"), seconds: 5)
        var outputs: [String] = []

        let result = CaptureService.mixRecording(sessionDir: dir, timing: TimingMetadata()) { _, _, _, output in
            outputs.append(output.lastPathComponent)
            try AudioFixtures.writeTone(to: output, seconds: 2.5)
            // A kill here leaves no finished audio (`killedMixIsRecovered`
            // covers the next launch).
            #expect(SessionManager.audioURL(in: dir) == nil)
            try AudioFixtures.writeTone(to: output, seconds: 5)
        }

        guard case .recorded = result else {
            Issue.record("expected .recorded, got \(result)")
            return
        }
        #expect(outputs == [RecordingRecovery.partialMixName])
        #expect(Self.exists(dir, "audio.m4a") && !Self.exists(dir, RecordingRecovery.partialMixName))
    }

    /// Finding 3: a mix that stops early is never renamed to `audio.m4a`.
    @Test("A mix shorter than the longest source is rejected and the CAFs stay")
    func shortMixIsRejected() throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent)
        try AudioFixtures.writeTone(to: dir.appendingPathComponent("audio.mic.caf"), seconds: 12)
        try AudioFixtures.writeTone(to: dir.appendingPathComponent("audio.sys.caf"), seconds: 8)

        #expect(throws: RecordingRecovery.RecoveryError.self) {
            try RecordingRecovery.mixSidecars(in: dir, timing: TimingMetadata()) { _, _, _, output in
                try AudioFixtures.writeTone(to: output, seconds: 8)
            }
        }
        #expect(!Self.exists(dir, "audio.m4a"))
        #expect(Self.exists(dir, "audio.mic.caf") && Self.exists(dir, "audio.sys.caf"))

        try RecordingRecovery.mixSidecars(in: dir, timing: TimingMetadata())
        #expect(abs(try AudioFixtures.duration(of: dir.appendingPathComponent("audio.m4a")) - 12) < 1)
    }

    // MARK: - Compressed copy checks

    @Test("sidecarDurationsMatch", arguments: [
        (Double?(60), Double?(60.4), true),
        (Double?(60), Double?(59.0), true),
        (Double?(60), Double?(58.9), false),
        (Double?(60), Double?.none, false),
        (Double?.none, Double?(60), false),
    ])
    func durationsMatch(raw: Double?, compressed: Double?, match: Bool) {
        #expect(SessionManager.sidecarDurationsMatch(raw: raw, compressed: compressed) == match)
    }

    /// Finding 3: recovery, then maintenance, on a CAF whose compressed copy
    /// comes out short. The raw CAF is the only full copy and must stay.
    @Test("Maintenance after recovery keeps a CAF whose compressed copy is short")
    func shortCompressedCopyKeepsCAF() async throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent)
        try AudioFixtures.writeTone(to: dir.appendingPathComponent("audio.mic.caf"), seconds: 20)
        try AudioFixtures.setModified(dir, to: Self.old)
        #expect(RecordingRecovery.recoverAll([dir]) == [dir])
        try AudioFixtures.setModified(dir, to: Self.old)

        let report = await SourceSidecarCompressor.maintainHistoricalSessions(
            in: parent,
            service: AudioProcessingService(backends: [ToneBackend(seconds: 6)]),
        )

        #expect(report.compressedFiles == 1)
        #expect(report.removedFiles == 0)
        #expect(Self.exists(dir, "audio.mic.caf"))
        #expect(abs(try AudioFixtures.duration(of: dir.appendingPathComponent("audio.mic.caf")) - 20) < 0.01)
    }

    // MARK: - Timing after a crash

    private static func span(frames: Int64, rate: Double, seconds: Double) -> RecordingRecovery.TrackSpan {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return .init(frames: frames, declaredRate: rate, start: start, end: start.addingTimeInterval(seconds))
    }

    @Test("estimateSysEffectiveRate")
    func rateEstimate() {
        let mic = Self.span(frames: 48_000 * 600, rate: 48_000, seconds: 600)
        let fastSys = Self.span(frames: 44_100 * 600, rate: 48_000, seconds: 600)
        let honestSys = Self.span(frames: 48_000 * 600 - 9_000, rate: 48_000, seconds: 600)
        typealias Estimate = RecordingRecovery.RateEstimate

        #expect(RecordingRecovery.estimateSysEffectiveRate(mic: mic, sys: fastSys) == Estimate.rate(44_100))
        #expect(RecordingRecovery.estimateSysEffectiveRate(mic: mic, sys: honestSys) == Estimate.rate(48_000))

        // Unsafe inputs keep the default.
        let short = Self.span(frames: 44_100 * 30, rate: 48_000, seconds: 30)
        let shortMic = Self.span(frames: 48_000 * 30, rate: 48_000, seconds: 30)
        let gappedMic = Self.span(frames: 48_000 * 540, rate: 48_000, seconds: 600)
        let oddSys = Self.span(frames: 46_000 * 600, rate: 48_000, seconds: 600)
        for (micSpan, sysSpan) in [
            (nil, fastSys), (mic, nil), (shortMic, short), (gappedMic, fastSys), (mic, oddSys),
        ] {
            let estimate = RecordingRecovery.estimateSysEffectiveRate(mic: micSpan, sys: sysSpan)
            guard case .skipped = estimate else {
                Issue.record("expected skipped, got \(estimate)")
                continue
            }
        }
    }

    /// Finding 4: a crash leaves only the early `timing.json` (anchors and
    /// the declared rate). Recovery fills the effective rate, so a tap that
    /// declared 48 kHz but delivered 44.1 kHz is mixed at its true length.
    @Test("Recovery estimates the sys rate from the early timing.json and the CAF dates")
    func recoveryFillsEffectiveRate() throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent)
        let micURL = dir.appendingPathComponent("audio.mic.caf")
        let sysURL = dir.appendingPathComponent("audio.sys.caf")
        // The mic is exact and stops after 61 s. Sys runs 120 s of wall time
        // and holds 44.1 kHz worth of frames in a file that declares 48 kHz.
        try AudioFixtures.writeTone(to: micURL, seconds: 61)
        try AudioFixtures.writeTone(to: sysURL, seconds: 120 * 44_100 / 48_000)
        let start = Self.old
        try TimingMetadata(
            micStartEpoch: start.timeIntervalSince1970,
            sysStartEpoch: start.timeIntervalSince1970,
            sysDeclaredSampleRate: 48_000,
        ).write(to: dir.appendingPathComponent("timing.json"))
        try AudioFixtures.setModified(micURL, to: start.addingTimeInterval(61))
        try AudioFixtures.setModified(sysURL, to: start.addingTimeInterval(120))

        let early = try TimingMetadata.read(from: dir.appendingPathComponent("timing.json"))
        #expect(RecordingRecovery.withEstimatedSysRate(early, sessionDir: dir).sysEffectiveSampleRate == 44_100)

        try RecordingRecovery.recover(sessionDir: dir)
        // Without the estimate sys plays fast and the mix is 110.25 s.
        #expect(abs(try AudioFixtures.duration(of: dir.appendingPathComponent("audio.m4a")) - 120) < 0.5)
    }

    @Test("Without start anchors the effective rate stays at the default")
    func noAnchorsKeepsDefault() throws {
        let parent = try Self.makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try Self.makeSession(in: parent)
        let timing = TimingMetadata(sysDeclaredSampleRate: 48_000)
        #expect(RecordingRecovery.withEstimatedSysRate(timing, sessionDir: dir) == timing)
        let measured = TimingMetadata(micStartEpoch: 1, sysStartEpoch: 1, sysEffectiveSampleRate: 44_100)
        #expect(RecordingRecovery.withEstimatedSysRate(measured, sessionDir: dir) == measured)
    }
}

// MARK: - Backend stub

/// Transcodes by writing a tone of a fixed length, so a test controls how
/// long the compressed copy is.
private actor ToneBackend: AudioProcessingBackend {
    nonisolated let backendID = "tone-stub"
    private let seconds: Double
    private(set) var calls = 0

    init(seconds: Double) {
        self.seconds = seconds
    }

    func availability() async -> AudioProcessingBackendAvailability {
        .available(backendID: backendID)
    }

    func transcode(_ request: AudioTranscodeRequest) async throws -> AudioTranscodeResult {
        calls += 1
        try AudioFixtures.writeTone(to: request.outputURL, seconds: seconds, sampleRate: 16_000)
        return AudioTranscodeResult(
            outputURL: request.outputURL,
            backendID: backendID,
            outputBytes: SourceAudioFiles.byteCount(request.outputURL),
            inputBytes: SourceAudioFiles.byteCount(request.inputURL),
        )
    }
}
