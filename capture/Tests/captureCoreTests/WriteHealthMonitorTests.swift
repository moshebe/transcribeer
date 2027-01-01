import AVFoundation
import Foundation
import Testing
@testable import CaptureCore

struct WriteHealthMonitorTests {
    private static func tone(frames: Int = 480, sampleRate: Double = 48_000) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }

    private static func tempCAF() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("health-\(UUID().uuidString).caf")
    }

    @Test("A file that cannot be opened is reported, not only logged")
    func openFailureIsReported() throws {
        let health = WriteHealthMonitor()
        // A folder that does not exist stands in for a removed drive.
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("gone-\(UUID().uuidString)/audio.mic.caf")
        let writer = SourceTrackWriter(url: url, health: health, source: "mic")

        writer.write(try Self.tone(), at: Date())
        writer.write(try Self.tone(), at: Date())

        let run = try #require(health.snapshot().failures["mic"])
        #expect(run.count == 2)
        #expect(!run.lastError.isEmpty)
    }

    @Test("Audio that cannot be converted is reported as its own kind")
    func conversionFailureIsReported() throws {
        let health = WriteHealthMonitor()
        let url = Self.tempCAF()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = SourceTrackWriter(url: url, health: health, source: "mic", makeConverter: { _, _ in nil })

        writer.write(try Self.tone(sampleRate: 48_000), at: Date())
        // A route change brings a new rate that cannot be converted.
        writer.write(try Self.tone(sampleRate: 24_000), at: Date())

        let snapshot = health.snapshot()
        #expect(snapshot.unconvertible["mic"]?.contains("24000") == true)
        #expect(snapshot.failures.isEmpty, "a conversion failure is not a write failure")

        writer.write(try Self.tone(sampleRate: 48_000), at: Date())
        #expect(health.snapshot().unconvertible.isEmpty, "a good write clears it")
    }

    @Test("A good write clears the failure run")
    func successClears() throws {
        let health = WriteHealthMonitor()
        let url = Self.tempCAF()
        defer { try? FileManager.default.removeItem(at: url) }
        health.recordFailure("earlier", source: "mic", at: 1)
        let writer = SourceTrackWriter(url: url, health: health, source: "mic")

        writer.write(try Self.tone(), at: Date())

        #expect(health.snapshot().failures.isEmpty)
    }

    @Test("A run keeps its first time, last time and count per source")
    func perSource() throws {
        let health = WriteHealthMonitor()
        health.recordFailure("mic gone", source: "mic", at: 10)
        health.recordSuccess(source: "system")
        health.recordFailure("mic gone again", source: "mic", at: 12)
        let run = try #require(health.snapshot().failures["mic"])
        #expect(run == WriteFailureRun(firstAt: 10, lastAt: 12, count: 2, lastError: "mic gone again"))
        health.recordSuccess(source: "mic")
        #expect(health.snapshot().failures.isEmpty)
    }

    @Test("Stopping the recorder disarms the monitor before the files close")
    func stopDisarms() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = DualAudioRecorder(sessionDir: dir)
        recorder.writeHealth.recordFailure("last buffer failed", source: "mic")

        _ = await recorder.stop()
        recorder.writeHealth.recordFailure("after stop", source: "mic")

        #expect(recorder.writeHealth.snapshot() == WriteHealth())
    }
}
