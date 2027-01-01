import AVFoundation
import Foundation
import Testing
@testable import CaptureCore

struct WriteHealthMonitorTests {
    private static func tone(frames: Int = 480) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }

    @Test("A file that cannot be opened is reported, not only logged")
    func openFailureIsReported() throws {
        let health = WriteHealthMonitor()
        // A folder that does not exist stands in for a removed drive.
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("gone-\(UUID().uuidString)/audio.mic.caf")
        let writer = SourceTrackWriter(url: url, health: health)

        writer.write(try Self.tone(), at: Date())

        let snapshot = health.snapshot()
        #expect(snapshot.failingSince != nil)
        #expect(snapshot.lastError?.isEmpty == false)
    }

    @Test("A good write clears the failure")
    func successClears() throws {
        let health = WriteHealthMonitor()
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ok-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        health.recordFailure("earlier", source: url.lastPathComponent, at: 1)
        let writer = SourceTrackWriter(url: url, health: health)

        writer.write(try Self.tone(), at: Date())

        #expect(health.snapshot().failingSince == nil)
    }

    @Test("A failing source is not hidden by a source that still writes")
    func perSource() {
        let health = WriteHealthMonitor()
        health.recordFailure("mic gone", source: "mic", at: 10)
        health.recordSuccess(source: "sys")
        health.recordFailure("mic gone", source: "mic", at: 12)
        #expect(health.snapshot().failingSince == 10)
        #expect(health.snapshot().lastError == "mic gone")
        health.recordSuccess(source: "mic")
        #expect(health.snapshot().failingSince == nil)
    }
}
