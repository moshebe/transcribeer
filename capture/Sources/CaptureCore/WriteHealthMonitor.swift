import Foundation
import os

/// One source's unbroken run of failed file writes, opens or pads. Times are
/// `ProcessInfo.systemUptime` seconds, like `SignalActivity`.
public struct WriteFailureRun: Equatable, Sendable {
    public var firstAt: TimeInterval
    public var lastAt: TimeInterval
    public var count: Int
    public var lastError: String

    public init(firstAt: TimeInterval, lastAt: TimeInterval, count: Int, lastError: String) {
        self.firstAt = firstAt
        self.lastAt = lastAt
        self.count = count
        self.lastError = lastError
    }
}

/// What a `WriteHealthMonitor` has seen of the capture file writes.
public struct WriteHealth: Equatable, Sendable {
    /// Sources whose file writes fail now, keyed by source name. A removed
    /// or full drive makes every source fail.
    public var failures: [String: WriteFailureRun]
    /// Sources whose audio cannot be converted to their file format now,
    /// with the reason. The other source keeps saving.
    public var unconvertible: [String: String]

    public init(failures: [String: WriteFailureRun] = [:], unconvertible: [String: String] = [:]) {
        self.failures = failures
        self.unconvertible = unconvertible
    }
}

/// Records, per source, failed file writes and audio that cannot be
/// converted. Without it the capture only logs them and the audio is lost
/// with no warning.
///
/// It only stores what happened. The app decides when to warn or stop,
/// reading `snapshot()` on its own schedule.
public final class WriteHealthMonitor: Sendable {
    private struct State {
        var failures: [String: WriteFailureRun] = [:]
        var unconvertible: [String: String] = [:]
        var armed = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Source names `DualAudioRecorder` reports under.
    public static let micSource = "mic"
    public static let systemSource = "system"

    public init() {}

    /// A good write ends both kinds of failure for `source`.
    public func recordSuccess(source: String) {
        state.withLock { state in
            if state.failures[source] != nil { state.failures[source] = nil }
            if state.unconvertible[source] != nil { state.unconvertible[source] = nil }
        }
    }

    public func recordFailure(
        _ message: String,
        source: String,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        state.withLock { state in
            guard state.armed else { return }
            if var run = state.failures[source] {
                run.lastAt = uptime
                run.count += 1
                run.lastError = message
                state.failures[source] = run
            } else {
                state.failures[source] = WriteFailureRun(firstAt: uptime, lastAt: uptime, count: 1, lastError: message)
            }
        }
    }

    public func recordConversionFailure(_ message: String, source: String) {
        state.withLock { state in
            guard state.armed else { return }
            state.unconvertible[source] = message
        }
    }

    /// The capture stopped: report nothing from now on, so a failure at the
    /// last buffer never turns a normal stop into a warning.
    public func disarm() {
        state.withLock { state in
            state.armed = false
            state.failures = [:]
            state.unconvertible = [:]
        }
    }

    public func snapshot() -> WriteHealth {
        state.withLock { WriteHealth(failures: $0.failures, unconvertible: $0.unconvertible) }
    }
}
