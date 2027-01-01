import AVFoundation
import Testing
@testable import CaptureCore

struct SignalActivityMonitorTests {
    // MARK: - Synthetic buffers

    private static func floatBuffer(
        channels: AVAudioChannelCount = 1,
        interleaved: Bool = false,
        frames: AVAudioFrameCount = 480,
        fill: (_ channel: Int, _ index: Int) -> Float = { _, _ in 0 }
    ) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: channels,
            interleaved: interleaved
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try #require(buffer.floatChannelData)
        if interleaved {
            for index in 0..<Int(frames * channels) {
                data[0][index] = fill(index % Int(channels), index / Int(channels))
            }
        } else {
            for channel in 0..<Int(channels) {
                for index in 0..<Int(frames) { data[channel][index] = fill(channel, index) }
            }
        }
        return buffer
    }

    private static func int16Buffer(sample: Int16) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        let data = try #require(buffer.int16ChannelData)
        for index in 0..<160 { data[0][index] = 0 }
        data[0][80] = sample
        return buffer
    }

    // MARK: - containsSignal

    @Test("Exact zeros carry no signal")
    func zerosAreSilent() throws {
        #expect(!SignalActivityMonitor.containsSignal(try Self.floatBuffer()))
        #expect(!SignalActivityMonitor.containsSignal(try Self.floatBuffer(channels: 2)))
        #expect(!SignalActivityMonitor.containsSignal(try Self.int16Buffer(sample: 0)))
    }

    /// A quiet room is far below any level gate, yet never exact zero.
    @Test("A noise floor far below -100 dBFS still counts as signal")
    func noiseFloorIsSignal() throws {
        let buffer = try Self.floatBuffer { _, index in index == 300 ? 1e-7 : 0 }
        #expect(SignalActivityMonitor.containsSignal(buffer))
    }

    @Test("Signal on the last channel or sample is found", arguments: [false, true])
    func signalInLastPlace(interleaved: Bool) throws {
        let buffer = try Self.floatBuffer(channels: 2, interleaved: interleaved) { channel, index in
            channel == 1 && index == 479 ? -0.2 : 0
        }
        #expect(SignalActivityMonitor.containsSignal(buffer))
    }

    @Test("Integer samples are read too")
    func integerSignal() throws {
        #expect(SignalActivityMonitor.containsSignal(try Self.int16Buffer(sample: -1)))
    }

    @Test("An empty buffer carries no signal")
    func emptyBuffer() throws {
        let buffer = try Self.floatBuffer { _, _ in 0.5 }
        buffer.frameLength = 0
        #expect(!SignalActivityMonitor.containsSignal(buffer))
    }

    // MARK: - observe / snapshot

    @Test("Snapshot records arm, buffer and signal times")
    func recordsTimes() throws {
        let monitor = SignalActivityMonitor()
        #expect(monitor.snapshot() == SignalActivity())

        monitor.arm(at: 10)
        monitor.observe(try Self.floatBuffer { _, _ in 0.1 }, generation: 1, at: 11)
        monitor.observe(try Self.floatBuffer(), generation: 1, at: 12)

        let activity = monitor.snapshot()
        #expect(activity.armedAt == 10)
        #expect(activity.lastBufferAt == 12)
        #expect(activity.lastSignalAt == 11)
        #expect(activity.generationStartedAt == 11)
    }

    @Test("A new capture generation starts with no signal")
    func generationResets() throws {
        let monitor = SignalActivityMonitor()
        monitor.arm(at: 0)
        monitor.observe(try Self.floatBuffer { _, _ in 0.1 }, generation: 1, at: 1)
        monitor.observe(try Self.floatBuffer(), generation: 2, at: 5)

        let activity = monitor.snapshot()
        #expect(activity.generationStartedAt == 5)
        #expect(activity.lastSignalAt == 1)
    }

    @Test("Disarm stops rules from judging the stream")
    func disarm() {
        let monitor = SignalActivityMonitor()
        monitor.arm(at: 1)
        monitor.disarm()
        #expect(monitor.snapshot().armedAt == nil)
    }

    /// Mixing after Stop can take longer than a silence threshold.
    @Test("Recorder stop disarms both monitors before it finishes the files")
    func recorderStopDisarms() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("signal-activity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = DualAudioRecorder(sessionDir: dir)
        recorder.micActivity.arm(at: 1)
        recorder.sysActivity.arm(at: 1)

        _ = await recorder.stop()

        #expect(recorder.micActivity.snapshot().armedAt == nil)
        #expect(recorder.sysActivity.snapshot().armedAt == nil)
    }

    // MARK: - Peak level

    @Test("Peak is the largest magnitude of any channel")
    func peakOfChannels() throws {
        let buffer = try Self.floatBuffer(channels: 2) { channel, index in
            channel == 1 && index == 10 ? -0.5 : 0.1
        }
        #expect(SignalActivityMonitor.peak(buffer) == 0.5)
        #expect(SignalActivityMonitor.peak(try Self.floatBuffer()) == 0)
        #expect(SignalActivityMonitor.peak(try Self.int16Buffer(sample: Int16.min)) == 1)
    }

    @Test("takePeakLevel returns the loudest buffer since the last read, then resets")
    func takePeakLevel() throws {
        let monitor = SignalActivityMonitor()
        monitor.arm(at: 0)
        monitor.observe(try Self.floatBuffer { _, _ in 0.25 }, generation: 1, at: 1)
        monitor.observe(try Self.floatBuffer { _, _ in 0.5 }, generation: 1, at: 2)
        monitor.observe(try Self.floatBuffer { _, _ in 0.125 }, generation: 1, at: 3)

        #expect(monitor.takePeakLevel() == 0.5)
        #expect(monitor.takePeakLevel() == 0)
    }

    @Test("Disarm clears the peak level")
    func disarmClearsPeak() throws {
        let monitor = SignalActivityMonitor()
        monitor.arm(at: 0)
        monitor.observe(try Self.floatBuffer { _, _ in 0.5 }, generation: 1, at: 1)
        monitor.disarm()
        #expect(monitor.takePeakLevel() == 0)
    }
}
