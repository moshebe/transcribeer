import AppKit
import CoreServices

/// Decides what happens when the app is asked to quit.
///
/// Pure: the caller reads the recording state and the quit reason from the
/// current AppleEvent. A user quit (menu, Cmd-Q, `brew upgrade --cask`) during
/// a recording asks first. Logout, restart and shutdown never show an alert,
/// because an alert there blocks the system; they stop the recording silently.
enum TerminationPolicy {
    enum QuitReason: Equatable, CaseIterable {
        case user
        case logout
        case restart
        case shutdown
    }

    /// Where the quit guard is when a quit request arrives.
    enum Phase: Equatable {
        case idle
        /// The "Stop and Quit" alert is open.
        case askingUser
        /// The stop runs; it calls `reply(toApplicationShouldTerminate:)`.
        case stopping
    }

    /// The effects of a quit request, as closures, so `reply` is testable
    /// without AppKit.
    struct Effects {
        /// Read only when idle.
        var isRecording: () -> Bool
        /// Shows the alert; `true` means stop and quit. Also `true` when
        /// `abortAlert` closed it for a system quit.
        var askUser: () -> Bool
        /// Closes the open alert (`NSApp.abortModal()`).
        var abortAlert: () -> Void
        /// Starts the stop; it replies to AppKit when done.
        var startStop: () -> Void
    }

    /// The reply to `applicationShouldTerminate`. Logout, restart and
    /// shutdown are never cancelled and never wait on an alert. A second
    /// user quit while one is handled is ignored.
    static func reply(reason: QuitReason, phase: Phase, effects: Effects) -> NSApplication.TerminateReply {
        switch phase {
        case .stopping:
            // The running stop replies and ends the app.
            return reason == .user ? .terminateCancel : .terminateLater
        case .askingUser:
            guard reason != .user else { return .terminateCancel }
            // The outer request's `askUser` returns true and starts the stop.
            effects.abortAlert()
            return .terminateLater
        case .idle:
            guard effects.isRecording() else { return .terminateNow }
            if reason == .user, !effects.askUser() { return .terminateCancel }
            effects.startStop()
            return .terminateLater
        }
    }

    /// Map the `kAEQuitReason` attribute of the quit AppleEvent. No attribute
    /// (menu quit, `NSApp.terminate`, a plain quit AppleEvent) is a user quit.
    static func quitReason(fromAppleEventCode code: OSType?) -> QuitReason {
        switch code {
        case OSType(kAELogOut), OSType(kAEReallyLogOut): .logout
        case OSType(kAEShowRestartDialog), OSType(kAERestart): .restart
        case OSType(kAEShowShutdownDialog), OSType(kAEShutDown): .shutdown
        default: .user
        }
    }
}
