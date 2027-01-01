import AVFoundation
@_spi(Testing) import CaptureCore
import Foundation
import Testing
@testable import TranscribeerApp

/// `CaptureService` keeps its stop state in statics, so these run one at a time.
@Suite(.serialized)
struct CaptureServiceTerminationTests {
    private static func makeSessionDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-quit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A recorder that has written two seconds of tone to both sources.
    private static func makeRecorder(sessionDir: URL) throws -> DualAudioRecorder {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false,
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000))
        buffer.frameLength = 96_000
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<96_000 {
            samples[index] = sin(Float(index) * 0.05) * 0.3
        }
        let recorder = DualAudioRecorder(sessionDir: sessionDir)
        recorder.writeMic(buffer)
        recorder.writeSys(buffer)
        return recorder
    }

    private static func exists(_ name: String, in dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    @Test("While terminating, finish closes the files and skips the mix")
    func terminatingSkipsMix() async throws {
        let dir = try Self.makeSessionDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try Self.makeRecorder(sessionDir: dir)

        CaptureService.setTerminatingForTesting(true)
        defer { CaptureService.setTerminatingForTesting(false) }
        let result = await CaptureService.finish(recorder: recorder, sessionDir: dir)

        guard case .interrupted = result else {
            Issue.record("expected .interrupted, got \(result)")
            return
        }
        #expect(!Self.exists("audio.m4a", in: dir))
        #expect(Self.exists("timing.json", in: dir))
        #expect(Self.exists("audio.mic.caf", in: dir))
        #expect(Self.exists("audio.sys.caf", in: dir))
    }

    @Test("A normal stop still mixes audio.m4a")
    func normalStopMixes() async throws {
        let dir = try Self.makeSessionDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try Self.makeRecorder(sessionDir: dir)

        CaptureService.setTerminatingForTesting(false)
        let result = await CaptureService.finish(recorder: recorder, sessionDir: dir)

        guard case .recorded = result else {
            Issue.record("expected .recorded, got \(result)")
            return
        }
        #expect(Self.exists("audio.m4a", in: dir))
    }

    @Test("stopForTermination returns at once when nothing records")
    func stopForTerminationWithoutRecording() async {
        defer { CaptureService.setTerminatingForTesting(false) }
        let clock = ContinuousClock()
        let start = clock.now
        // "At once" means it does not wait for the timeout. Compare with the
        // timeout, not with a short wall-clock limit: a busy machine is slow.
        let stop = await CaptureService.stopForTermination(timeout: .seconds(3600))
        #expect(stop == .notRecording)
        #expect(start.duration(to: clock.now) < .seconds(600))
    }

    /// Finding 7: the quit stop against a running capture.
    @Test("stopForTermination stops a running capture: .interrupted, files closed, no audio.m4a")
    func stopForTerminationStopsRunningCapture() async throws {
        let dir = try Self.makeSessionDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { CaptureService.setTerminatingForTesting(false) }
        CaptureService.prepareForRecording()
        let recorder = try Self.makeRecorder(sessionDir: dir)
        let capture = Task {
            await CaptureService.captureUntilStopped(recorder: recorder, sessionDir: dir, duration: nil)
        }

        let stop = await CaptureService.stopForTermination(timeout: .seconds(5))
        let result = await capture.value

        #expect(stop == .filesClosed)
        guard case .interrupted = result else {
            Issue.record("expected .interrupted, got \(result)")
            return
        }
        #expect(!Self.exists("audio.m4a", in: dir))
        #expect(!Self.exists(RecordingRecovery.partialMixName, in: dir))
        #expect(Self.exists("audio.mic.caf", in: dir) && Self.exists("audio.sys.caf", in: dir))
        #expect(Self.exists("timing.json", in: dir))
    }

    /// Finding 2: a quit while the mix runs must not wait for the mix.
    @Test("stopForTermination returns at once with .mixing while the mix runs")
    func stopForTerminationDuringMix() async throws {
        let dir = try Self.makeSessionDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { CaptureService.setTerminatingForTesting(false) }
        CaptureService.prepareForRecording()
        let recorder = try Self.makeRecorder(sessionDir: dir)
        let mixStarted = OneShotSignal()
        let release = DispatchSemaphore(value: 0)
        let capture = Task {
            await CaptureService.captureUntilStopped(
                recorder: recorder,
                sessionDir: dir,
                duration: nil,
            ) { _, _, _, out in
                mixStarted.fire()
                release.wait()
                try AudioFixtures.writeTone(to: out, seconds: 2)
            }
        }
        CaptureService.stop()
        #expect(await mixStarted.wait(timeout: .seconds(10)))

        let clock = ContinuousClock()
        let start = clock.now
        let stop = await CaptureService.stopForTermination(timeout: .seconds(3600))
        let elapsed = start.duration(to: clock.now)
        release.signal()
        _ = await capture.value

        guard case .mixing = stop else {
            Issue.record("expected .mixing, got \(stop)")
            return
        }
        // Far below the timeout: it did not wait for the mix.
        #expect(elapsed < .seconds(600))
    }

    @Test("Files-closed signal: fire before, during, and never")
    func filesClosedSignal() async {
        let early = OneShotSignal()
        early.fire()
        #expect(await early.wait(timeout: .seconds(1)))

        let during = OneShotSignal()
        async let waited = during.wait(timeout: .seconds(5))
        try? await Task.sleep(for: .milliseconds(20))
        during.fire()
        #expect(await waited)

        let never = OneShotSignal()
        #expect(await never.wait(timeout: .milliseconds(20)) == false)
    }
}
