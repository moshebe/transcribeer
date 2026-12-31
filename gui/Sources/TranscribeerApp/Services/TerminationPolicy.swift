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

    enum Decision: Equatable {
        /// Quit now: nothing is recording.
        case now
        /// Show the "Stop and Quit" / "Cancel" alert.
        case askUser
        /// Close the recording files and quit, without an alert.
        case stopSilently
    }

    static func decide(isRecording: Bool, quitReason: QuitReason) -> Decision {
        guard isRecording else { return .now }
        return quitReason == .user ? .askUser : .stopSilently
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
