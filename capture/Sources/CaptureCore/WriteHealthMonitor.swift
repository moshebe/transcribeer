import Foundation
import os

/// What a `WriteHealthMonitor` has seen of the capture file writes. Times are
/// `ProcessInfo.systemUptime` seconds, like `SignalActivity`.
public struct WriteHealth: Equatable, Sendable {
    /// First failure of the source that has failed the longest without a
    /// good write since. Nil while every source writes.
    public var failingSince: TimeInterval?
    /// Text of the latest failure, for the session run log.
    public var lastError: String?

    public init(failingSince: TimeInterval? = nil, lastError: String? = nil) {
        self.failingSince = failingSince
        self.lastError = lastError
    }
}

/// Records, per source file, whether writes fail. A removed or full drive
/// makes every write fail; without this the capture only logs it and the
/// audio is lost with no warning.
///
/// It only stores timestamps. The app decides when to stop, reading
/// `snapshot()` on its own schedule.
public final class WriteHealthMonitor: Sendable {
    private struct State {
        var failingSince: [String: TimeInterval] = [:]
        var lastError: String?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func recordSuccess(source: String) {
        state.withLock { state in
            if state.failingSince[source] != nil { state.failingSince[source] = nil }
        }
    }

    public func recordFailure(
        _ message: String,
        source: String,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        state.withLock { state in
            if state.failingSince[source] == nil { state.failingSince[source] = uptime }
            state.lastError = message
        }
    }

    public func snapshot() -> WriteHealth {
        state.withLock { state in
            let since = state.failingSince.values.min()
            return WriteHealth(failingSince: since, lastError: since == nil ? nil : state.lastError)
        }
    }
}
