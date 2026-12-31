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

    @Test("stopForTermination times out when no recording closes its files")
    func stopForTerminationTimesOut() async {
        defer { CaptureService.setTerminatingForTesting(false) }
        let closed = await CaptureService.stopForTermination(timeout: .milliseconds(50))
        #expect(!closed)
    }

    @Test("Files-closed signal: fire before, during, and never")
    func filesClosedSignal() async {
        let early = FilesClosedSignal()
        early.fire()
        #expect(await early.wait(timeout: .seconds(1)))

        let during = FilesClosedSignal()
        async let waited = during.wait(timeout: .seconds(5))
        try? await Task.sleep(for: .milliseconds(20))
        during.fire()
        #expect(await waited)

        let never = FilesClosedSignal()
        #expect(await never.wait(timeout: .milliseconds(20)) == false)
    }
}
