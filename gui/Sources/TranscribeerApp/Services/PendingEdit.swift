import Foundation

/// An edit that is saved after a short pause in typing.
///
/// `flush()` saves it at once: when the user opens another meeting, closes
/// the window or quits. `action` keeps the meeting it was typed in, so a late
/// save never writes to the meeting that is open now.
@MainActor
final class PendingEdit {
    private var task: Task<Void, Never>?
    private var action: (() -> Void)?

    var isPending: Bool { action != nil }

    /// Replaces the edit that waits, and starts the pause again.
    func schedule(after delay: Duration, _ action: @escaping () -> Void) {
        task?.cancel()
        self.action = action
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Saves the edit that waits, if there is one.
    func flush() {
        task?.cancel()
        task = nil
        let waiting = action
        action = nil
        waiting?()
    }

    /// Drops the edit that waits.
    func cancel() {
        task?.cancel()
        task = nil
        action = nil
    }
}
