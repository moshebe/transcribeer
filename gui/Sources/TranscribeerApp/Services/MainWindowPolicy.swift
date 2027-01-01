import Foundation

/// Decides if the main window opens when the app starts.
enum MainWindowPolicy {
    /// Passed by the launch agent, which starts the app at login.
    static let backgroundArgument = "--background"

    /// Open the window when the user starts the app. Stay in the menu bar when
    /// the app starts at login, or when macOS starts it for another reason,
    /// such as a click on a notification (`isDefaultLaunch` is `false`).
    static func opensAtLaunch(arguments: [String], isLoginItem: Bool, isDefaultLaunch: Bool?) -> Bool {
        !arguments.contains(backgroundArgument) && !isLoginItem && isDefaultLaunch != false
    }
}
