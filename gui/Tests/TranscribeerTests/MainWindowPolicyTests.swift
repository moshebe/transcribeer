import AppKit
import Testing
@testable import TranscribeerApp

struct MainWindowPolicyTests {
    @Test("A start by the user opens the main window", arguments: [true, nil] as [Bool?])
    func userLaunch(isDefaultLaunch: Bool?) {
        #expect(MainWindowPolicy.opensAtLaunch(
            arguments: ["TranscribeerApp"], isLoginItem: false, isDefaultLaunch: isDefaultLaunch,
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
    @Test("Opening the running app again requests the main window")
    func reopen() {
        let delegate = AppDelegate()
        var requests = 0

        _ = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        delegate.mainWindowRequests.setHandler { _ in requests += 1 }
        _ = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true)

        #expect(requests == 2)
    }
}
