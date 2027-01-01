import Testing
@testable import TranscribeerApp

struct MainWindowPolicyTests {
    @Test("A start by the user opens the main window")
    func userLaunch() {
        #expect(MainWindowPolicy.opensAtLaunch(
            arguments: ["TranscribeerApp"], isLoginItem: false, isDefaultLaunch: true,
        ))
    }

    @Test("A start at login stays in the menu bar")
    func loginLaunch() {
        #expect(!MainWindowPolicy.opensAtLaunch(
            arguments: ["TranscribeerApp"], isLoginItem: true, isDefaultLaunch: true,
        ))
        #expect(!MainWindowPolicy.opensAtLaunch(
            arguments: ["TranscribeerApp", MainWindowPolicy.backgroundArgument],
            isLoginItem: false,
            isDefaultLaunch: true,
        ))
    }

    @Test("A start from a notification does not open the main window")
    func notificationLaunch() {
        #expect(!MainWindowPolicy.opensAtLaunch(
            arguments: ["TranscribeerApp"], isLoginItem: false, isDefaultLaunch: false,
        ))
    }

    @MainActor
    // No `NSApplication.shared` here: creating it in the test process breaks
    // the timing of other main-actor tests.
    @Test("A main window request waits for the scene, later ones arrive at once")
    func requests() {
        let delegate = AppDelegate()
        var requests = 0

        delegate.mainWindowRequests.deliver(())
        delegate.mainWindowRequests.setHandler { _ in requests += 1 }
        delegate.mainWindowRequests.deliver(())

        #expect(requests == 2)
    }
}
