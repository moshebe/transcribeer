import AppKit
import Testing
@testable import TranscribeerApp

@MainActor
struct NonBlockingAlertTests {
    private func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Test"
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Skip")
        return alert
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<6_000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("The main actor goes on while the alert waits, and the pressed button is the answer")
    func answers() async throws {
        let alert = makeAlert()
        let answer = Task { await NonBlockingAlert.show(alert) }
        // Reaching this loop while the alert is open shows that nothing blocks.
        try await waitUntil { alert.buttons[1].target != nil && alert.window.isVisible }
        alert.buttons[0].performClick(nil)
        #expect(await answer.value == 0)
        #expect(!alert.window.isVisible)
    }

    @Test("A cancelled job closes the alert and gets the button that does nothing")
    func cancel() async throws {
        let alert = makeAlert()
        let answer = Task { await NonBlockingAlert.show(alert) }
        try await waitUntil { alert.window.isVisible }
        answer.cancel()
        #expect(await answer.value == 1)
        #expect(!alert.window.isVisible)
    }
}
