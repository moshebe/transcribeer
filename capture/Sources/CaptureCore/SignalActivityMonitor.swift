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
    /// True when the current generation delivered a non-zero sample.
    public var hasSignalSinceGenerationStart = false

    public init(
        armedAt: TimeInterval? = nil,
        lastBufferAt: TimeInterval? = nil,
        lastSignalAt: TimeInterval? = nil,
        generationStartedAt: TimeInterval? = nil,
        hasSignalSinceGenerationStart: Bool = false
    ) {
        self.armedAt = armedAt
        self.lastBufferAt = lastBufferAt
        self.lastSignalAt = lastSignalAt
        self.generationStartedAt = generationStartedAt
        self.hasSignalSinceGenerationStart = hasSignalSinceGenerationStart
    }
}

/// Records, per buffer, whether a capture stream carries any signal.
///
/// It only stores timestamps. The decision to warn lives in the app, which
/// reads `snapshot()` on its own schedule. The per-buffer path does one
/// `vDSP_maxmgv` per channel and takes an unfair lock: no allocation and no
/// UI work.
///
/// "Signal" means any sample that is not exactly zero. A live microphone in a
/// silent room still sends dither and noise; only a dead input (closed
/// MacBook lid, muted or broken device) sends exact zeros.
public final class SignalActivityMonitor: Sendable {
    private struct State {
        var activity = SignalActivity()
        var generation: Int?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Mark the stream as started. Rules measure silence from this moment.
    public func arm(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        state.withLock { $0.activity.armedAt = uptime }
    }

    /// Record one buffer. Safe to call from any thread.
    public func observe(
        _ buffer: AVAudioPCMBuffer,
        generation: Int,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let hasSignal = Self.containsSignal(buffer)
        state.withLock { state in
            if state.generation != generation {
                state.generation = generation
                state.activity.generationStartedAt = uptime
                state.activity.hasSignalSinceGenerationStart = false
            }
            state.activity.lastBufferAt = uptime
            if hasSignal {
                state.activity.lastSignalAt = uptime
                state.activity.hasSignalSinceGenerationStart = true
            }
        }
    }

    public func snapshot() -> SignalActivity {
        state.withLock { $0.activity }
    }

    /// True when any sample in the buffer is not exactly zero. A format this
    /// cannot read counts as signal, so an unknown format never warns.
    static func containsSignal(_ buffer: AVAudioPCMBuffer) -> Bool {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return false }
        let format = buffer.format
        let channels = Int(format.channelCount)
        // Interleaved data sits in one buffer of frames * channels samples.
        let planes = format.isInterleaved ? 1 : channels
        let samplesPerPlane = format.isInterleaved ? frames * channels : frames

        if let data = buffer.floatChannelData {
            for plane in 0..<planes {
                var peak: Float = 0
                vDSP_maxmgv(data[plane], 1, &peak, vDSP_Length(samplesPerPlane))
                if peak != 0 { return true }
            }
            return false
        }
        if let data = buffer.int16ChannelData {
            return (0..<planes).contains { plane in
                UnsafeBufferPointer(start: data[plane], count: samplesPerPlane).contains { $0 != 0 }
            }
        }
        if let data = buffer.int32ChannelData {
            return (0..<planes).contains { plane in
                UnsafeBufferPointer(start: data[plane], count: samplesPerPlane).contains { $0 != 0 }
            }
        }
        return true
    }
}
