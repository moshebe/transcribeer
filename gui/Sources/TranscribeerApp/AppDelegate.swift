import AppKit
import os.log
import UserNotifications

private let logger = Logger(subsystem: "com.transcribeer", category: "delegate")
private let hotkeyLogger = Logger(subsystem: "com.transcribeer", category: "hotkey")

/// App-wide build metadata.
enum AppBuild {
    /// `true` when compiled with `-DDEV_BUILD` (i.e. via `make dev` / `make gui-build`).
    /// Compile-time constant — dead code is stripped in release builds that
    /// omit the flag, so there is zero runtime overhead.
    static let isDevBuild: Bool = {
        #if DEV_BUILD
        return true
        #else
        return false
        #endif
    }()
}

/// Handles app lifecycle events and notification delegation.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var onRecord: (() -> Void)?
    var onCancelAutoRecord: (() -> Void)?
    /// Completion actions from notifications. They wait here until the scene
    /// installs its handler, so an early click is not lost.
    let completions = PendingDelivery<CompletionAction>()
    /// Requests to show the main window. They wait here until the scene
    /// installs its handler, because launch finishes before that.
    let mainWindowRequests = PendingDelivery<Void>()
    /// Read and stopped by the quit guard. The scene sets it.
    weak var runner: PipelineRunner?
    /// Where the quit guard is (see `TerminationPolicy.reply`).
    private var quitPhase: TerminationPolicy.Phase = .idle
    /// Set when a logout, restart or shutdown closed the quit alert.
    private var systemQuitClosedAlert = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("applicationDidFinishLaunching")
        configureAppIcon()
        ShellEnvironment.load()
        NotificationManager.setup()
        UNUserNotificationCenter.current().delegate = self
        UsageLedger.shared.start()
        SilentAudioWatcher.removeLeftoverNotifications()
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil,
        )
        if MainWindowPolicy.opensAtLaunch(
            arguments: CommandLine.arguments,
            isLoginItem: Self.launchedAsLoginItem,
            isDefaultLaunch: notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true,
        ) {
            mainWindowRequests.deliver(())
        }
        logger.info("startup complete")
    }

    // MARK: - Main window

    /// The app is opened again while it runs, for example from Spotlight, the
    /// Dock or Finder. The menu bar icon can be hidden, so show the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        mainWindowRequests.deliver(())
        return false
    }

    /// True when macOS started the app from Login Items.
    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication)
        else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    // MARK: - Quit guard

    /// Longest wait for the recording files to close before the app quits.
    private static let quitStopTimeout: Duration = .seconds(3)

    /// While recording, close the capture files before the app quits. The mix
    /// is left to `RecordingRecovery` at the next launch, because it can take
    /// minutes. A user quit asks first; logout, restart and shutdown do not,
    /// and they close an open alert. The decision is
    /// `TerminationPolicy.reply`.
    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let code = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?
            .enumCodeValue
        let reason = TerminationPolicy.quitReason(fromAppleEventCode: code)
        logger.info(
            """
            quit requested reason=\(String(describing: reason), privacy: .public) \
            phase=\(String(describing: self.quitPhase), privacy: .public)
            """
        )
        return TerminationPolicy.reply(reason: reason, phase: quitPhase, effects: .init(
            isRecording: { [weak self] in self?.runner?.state.isRecording ?? false },
            askUser: confirmStopAndQuit,
            abortAlert: closeAlertForSystemQuit,
            startStop: startStopForQuit,
        ))
    }

    @MainActor
    private func startStopForQuit() {
        quitPhase = .stopping
        Task { @MainActor in
            let done = await runner?.stopForTermination(timeout: Self.quitStopTimeout) ?? true
            logger.info("quit: recording stopped=\(done, privacy: .public)")
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    /// "Stop and Quit" (default) or "Cancel". Returns `true` to quit, also
    /// when a logout, restart or shutdown closed the alert.
    @MainActor
    private func confirmStopAndQuit() -> Bool {
        quitPhase = .askingUser
        systemQuitClosedAlert = false
        defer { quitPhase = .idle }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Recording in progress. Stop and save it?"
        alert.informativeText = "Transcribeer saves the audio now. "
            + "It finishes the recording the next time you open the app."
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        return response == .alertFirstButtonReturn || systemQuitClosedAlert
    }

    @MainActor
    private func closeAlertForSystemQuit() {
        guard quitPhase == .askingUser else { return }
        logger.info("quit: system quit closes the alert")
        systemQuitClosedAlert = true
        NSApp.abortModal()
    }

    /// Logout, restart or shutdown was requested. If the quit alert is open,
    /// close it, so the system quit is never blocked by it.
    @objc
    @MainActor
    private func workspaceWillPowerOff(_ notification: Notification) {
        closeAlertForSystemQuit()
    }

    /// The Dock menu shows the processing status in one line, like the menu bar.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let runner, let line = MenuStatusLine.forState(
            runner.state,
            progress: runner.transcriptionProgress,
            summary: runner.processingSummary,
        ) else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: line.title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
        return menu
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        // The quit stop saves them too; this covers a quit it did not run.
        runner?.recordingNotes.flush()
        SessionIndexWriter.shared.appWillTerminate()
        GlobalHotkeyManager.shared.unregisterAll()
        SubscriptionCLIRunner.stopAll()
        SilentAudioWatcher.removeLeftoverNotifications()
    }

    // MARK: - Global hotkey

    /// Register (or re-register) the "open app" hotkey from the given config.
    /// Safe to call multiple times — re-registers on each config change.
    @MainActor
    func applyHotkey(from config: AppConfig) {
        // Always unregister the previous binding first (id 1 = open-app).
        GlobalHotkeyManager.shared.unregister(id: 1)

        let hotkeyString = config.openAppHotkey
        guard !hotkeyString.isEmpty else {
            hotkeyLogger.info("open-app hotkey disabled (empty config)")
            return
        }
        guard let descriptor = HotkeyDescriptor.parse(hotkeyString) else {
            hotkeyLogger.error("could not parse open_app_hotkey: \(hotkeyString, privacy: .public)")
            return
        }

        do {
            try GlobalHotkeyManager.shared.register(
                id: 1,
                keyCode: descriptor.keyCode,
                modifiers: descriptor.modifiers
            ) { [mainWindowRequests] in
                hotkeyLogger.info("open-app hotkey fired — opening the main window")
                mainWindowRequests.deliver(())
            }
        } catch {
            hotkeyLogger.error("hotkey registration error: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor
    private func configureAppIcon() {
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else {
            logger.error("AppIcon.icns missing from bundle resources")
            return
        }
        guard let icon = NSImage(contentsOf: iconURL) else {
            logger.error("Failed to load AppIcon.icns at \(iconURL.path)")
            return
        }
        NSApp.applicationIconImage = icon
        DockTileBadger.register(baseIcon: icon)
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        let intent = NotificationManager.intent(
            actionIdentifier: response.actionIdentifier,
            categoryIdentifier: response.notification.request.content.categoryIdentifier,
            userInfo: response.notification.request.content.userInfo
        )
        switch intent {
        case .record: onRecord?()
        case .cancelAutoRecord: onCancelAutoRecord?()
        case .completion(let action): completions.deliver(action)
        case .none: break
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
