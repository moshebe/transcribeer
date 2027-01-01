import Foundation

/// Calls `onIdle` once when `touch()` was not called for `timeout` seconds.
/// Used to stop a child process that stopped printing.
final class IdleWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var lastActivity = Date()
    private var fired = false
    private var task: Task<Void, Never>?

    init(timeout: TimeInterval, onIdle: @escaping @Sendable () -> Void) {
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
        lock.withLock { lastActivity = Date() }
    }

    /// True once `onIdle` was called.
    var didFire: Bool {
        lock.withLock { fired }
    }

    func stop() {
        task?.cancel()
    }

    private func secondsLeft(_ timeout: TimeInterval) -> TimeInterval {
        lock.withLock { timeout - Date().timeIntervalSince(lastActivity) }
    }

    private func markFired() {
        lock.withLock { fired = true }
    }
}
