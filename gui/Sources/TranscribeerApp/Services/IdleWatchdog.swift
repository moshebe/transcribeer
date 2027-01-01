import Foundation

/// Calls `onIdle` once when `touch()` was not called for `timeout` seconds.
/// Used to stop a child process that stopped printing.
final class IdleWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var lastActivity: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private var fired = false
    private var task: Task<Void, Never>?

    /// Seconds since the Mac started, without the time it slept: closing the
    /// lid during a run must not look like a tool that prints nothing.
    static let uptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// `now` is injected so a test can move the clock by hand.
    init(
        timeout: TimeInterval,
        now: @escaping @Sendable () -> TimeInterval = IdleWatchdog.uptime,
        onIdle: @escaping @Sendable () -> Void,
    ) {
        self.now = now
        lastActivity = now()
        task = Task.detached { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.secondsLeft(timeout) else { return }
                if wait <= 0 {
                    self?.markFired()
                    onIdle()
                    return
                }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    deinit {
        task?.cancel()
    }

    /// Record activity: the countdown starts again.
    func touch() {
        lock.withLock { lastActivity = now() }
    }

    /// True once `onIdle` was called.
    var didFire: Bool {
        lock.withLock { fired }
    }

    func stop() {
        task?.cancel()
    }

    private func secondsLeft(_ timeout: TimeInterval) -> TimeInterval {
        lock.withLock { timeout - (now() - lastActivity) }
    }

    private func markFired() {
        lock.withLock { fired = true }
    }
}
