import AppKit

/// Shows an `NSAlert` as a normal window and waits for the answer without
/// stopping the app.
///
/// `NSAlert.runModal()` blocks the main thread until somebody answers. With
/// nobody at the Mac, a meeting could then not start to record by itself.
@MainActor
final class NonBlockingAlert: NSObject {
    private let alert: NSAlert
    private var continuation: CheckedContinuation<Int, Never>?

    private init(_ alert: NSAlert) {
        self.alert = alert
    }

    /// Shows `alert` and returns the index of the button the user pressed.
    /// A cancelled task closes the alert and returns the last button, which
    /// must be the one that does nothing.
    static func show(_ alert: NSAlert) async -> Int {
        let presenter = NonBlockingAlert(alert)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { presenter.present($0) }
        } onCancel: {
            Task { @MainActor in presenter.finish(alert.buttons.count - 1) }
        }
    }

    private func present(_ continuation: CheckedContinuation<Int, Never>) {
        self.continuation = continuation
        for (index, button) in alert.buttons.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(pressed)
        }
        alert.layout()
        alert.window.level = .floating
        alert.window.isReleasedWhenClosed = false
        alert.window.center()
        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeKeyAndOrderFront(nil)
        if Task.isCancelled { finish(alert.buttons.count - 1) }
    }

    @objc private func pressed(_ button: NSButton) {
        finish(button.tag)
    }

    private func finish(_ index: Int) {
        guard let continuation else { return }
        self.continuation = nil
        alert.window.orderOut(nil)
        continuation.resume(returning: index)
    }
}
