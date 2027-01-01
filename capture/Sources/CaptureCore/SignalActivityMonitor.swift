import Accelerate
import AVFoundation
import Foundation
import os

/// What a `SignalActivityMonitor` has seen of one capture stream. Times are
/// `ProcessInfo.systemUptime` seconds, so they never jump with the wall clock.
public struct SignalActivity: Equatable, Sendable {
    /// When the stream started. Nil until `arm(at:)`; a rule must not judge
    /// a stream that has not started.
    public var armedAt: TimeInterval?
    /// When the last buffer arrived, of any content.
    public var lastBufferAt: TimeInterval?
    /// When the last buffer with at least one non-zero sample arrived.
    public var lastSignalAt: TimeInterval?
    /// When the current capture generation started. The capture rebuilds
    /// itself after a route change, and a new route can fail on its own.
    public var generationStartedAt: TimeInterval?

    public init(
        armedAt: TimeInterval? = nil,
        lastBufferAt: TimeInterval? = nil,
        lastSignalAt: TimeInterval? = nil,
        generationStartedAt: TimeInterval? = nil
    ) {
        self.armedAt = armedAt
        self.lastBufferAt = lastBufferAt
        self.lastSignalAt = lastSignalAt
        self.generationStartedAt = generationStartedAt
    }
}

/// Records, per buffer, whether a capture stream carries any signal.
///
/// It only stores timestamps and the loudest peak since the last read. The
/// decision to warn lives in the app, which reads `snapshot()` and
/// `takePeakLevel()` on its own schedule. The per-buffer path does one
/// `vDSP_maxmgv` per channel and takes an unfair lock: no allocation and no
/// UI work. It runs on the task that writes the file, never in the Core Audio
/// callback.
///
/// "Signal" means any sample that is not exactly zero. A live microphone in a
/// silent room still sends dither and noise; only a dead input (closed
/// MacBook lid, muted or broken device) sends exact zeros.
public final class SignalActivityMonitor: Sendable {
    private struct State {
        var activity = SignalActivity()
        var generation: Int?
        /// Loudest sample magnitude (0...1) since the last `takePeakLevel()`.
        var peakSinceRead: Float = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Mark the stream as started. Rules measure silence from this moment.
    public func arm(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        state.withLock { $0.activity.armedAt = uptime }
    }

    /// Mark the stream as stopped. Rules do not judge a stopped stream, so
    /// the time spent mixing after Stop never counts as silence.
    public func disarm() {
        state.withLock { state in
            state.activity.armedAt = nil
            state.peakSinceRead = 0
        }
    }

    /// Record one buffer. Safe to call from any thread.
    public func observe(
        _ buffer: AVAudioPCMBuffer,
        generation: Int,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let peak = Self.peak(buffer)
        // A format `peak` cannot read counts as signal, so it never warns.
        let hasSignal = peak.map { $0 != 0 } ?? true
        state.withLock { state in
            if let peak, peak > state.peakSinceRead { state.peakSinceRead = peak }
            if state.generation != generation {
                state.generation = generation
                state.activity.generationStartedAt = uptime
            }
            state.activity.lastBufferAt = uptime
            if hasSignal {
                state.activity.lastSignalAt = uptime
            }
        }
    }

    public func snapshot() -> SignalActivity {
        state.withLock { $0.activity }
    }

    /// The loudest sample magnitude (0 = silence, 1 = full scale) since the
    /// last call, for a live level meter. Resets to 0, so it needs one reader.
    public func takePeakLevel() -> Float {
        state.withLock { state in
            defer { state.peakSinceRead = 0 }
            return state.peakSinceRead
        }
    }

    /// True when any sample in the buffer is not exactly zero. A format this
    /// cannot read counts as signal, so an unknown format never warns.
    static func containsSignal(_ buffer: AVAudioPCMBuffer) -> Bool {
        peak(buffer).map { $0 != 0 } ?? true
    }

    /// The largest sample magnitude in the buffer, scaled to 0...1. Nil for a
    /// sample format it cannot read. Reads the samples in place: no copy.
    static func peak(_ buffer: AVAudioPCMBuffer) -> Float? {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let format = buffer.format
        let channels = Int(format.channelCount)
        // Interleaved data sits in one buffer of frames * channels samples.
        let planes = format.isInterleaved ? 1 : channels
        let samplesPerPlane = format.isInterleaved ? frames * channels : frames

        if let data = buffer.floatChannelData {
            var peak: Float = 0
            for plane in 0..<planes {
                var planePeak: Float = 0
                vDSP_maxmgv(data[plane], 1, &planePeak, vDSP_Length(samplesPerPlane))
                peak = max(peak, planePeak)
            }
            return min(peak, 1)
        }
        if let data = buffer.int16ChannelData {
            let peak = (0..<planes).reduce(UInt16(0)) { peak, plane in
                UnsafeBufferPointer(start: data[plane], count: samplesPerPlane)
                    .reduce(peak) { max($0, $1.magnitude) }
            }
            return min(Float(peak) / Float(Int16.max), 1)
        }
        if let data = buffer.int32ChannelData {
            let peak = (0..<planes).reduce(UInt32(0)) { peak, plane in
                UnsafeBufferPointer(start: data[plane], count: samplesPerPlane)
                    .reduce(peak) { max($0, $1.magnitude) }
            }
            return min(Float(peak) / Float(Int32.max), 1)
        }
        return nil
    }
}
