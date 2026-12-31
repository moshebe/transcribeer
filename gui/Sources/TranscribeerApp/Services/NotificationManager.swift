import TranscribeerCore
import UserNotifications

/// Wraps UNUserNotificationCenter for transcription notifications.
enum NotificationManager {
    static let meetingCategory = "MEETING_DETECTED"
    static let meetingCountdownCategory = "MEETING_AUTO_RECORD_COUNTDOWN"
    static let recordAction = "record"
    static let cancelAutoRecordAction = "cancel_auto_record"
    static let meetingIdentifier = "meeting_detected"
    static let meetingCountdownIdentifier = "meeting_auto_record_countdown"
    /// Silent-audio warnings during a recording. No actions: a click on one
    /// must not start or stop a recording.
    static let silentAudioCategory = "SILENT_AUDIO_WARNING"
    /// "Transcription complete". Carries the session path in `userInfo`.
    static let sessionDoneCategory = "SESSION_DONE"
    static let showInFinderAction = "show_in_finder"
    static let sessionPathKey = "sessionPath"

    // MARK: - Response routing

    /// What the app does when the user responds to a notification.
    enum ResponseIntent: Equatable {
        case record
        case cancelAutoRecord
        case completion(CompletionAction)
        case none
    }

    /// Map a notification response to an intent.
    ///
    /// Each action counts only in the category that owns it. A click on the
    /// notification body starts a recording only for the meeting-detected
    /// prompt. Status notifications ("Transcription complete", errors) and
    /// the countdown body (recording is already queued) do nothing.
    ///
    /// A click on "Transcription complete" opens the session in History. Its
    /// "Show in Finder" button reveals the folder. Both need the session path
    /// in `userInfo`; without it they do nothing.
    static func intent(
        actionIdentifier: String,
        categoryIdentifier: String,
        userInfo: [AnyHashable: Any] = [:]
    ) -> ResponseIntent {
        if categoryIdentifier == sessionDoneCategory {
            guard let path = userInfo[sessionPathKey] as? String, !path.isEmpty else { return .none }
            switch actionIdentifier {
            case UNNotificationDefaultActionIdentifier: return .completion(.primary(sessionPath: path))
            case showInFinderAction: return .completion(.secondary(sessionPath: path))
            default: return .none
            }
        }
        return switch (categoryIdentifier, actionIdentifier) {
        case (meetingCategory, recordAction), (meetingCategory, UNNotificationDefaultActionIdentifier): .record
        case (meetingCountdownCategory, cancelAutoRecordAction): .cancelAutoRecord
        // Arrives during a recording; only the notification itself is shown.
        case (silentAudioCategory, _): .none
        default: .none
        }
    }

    static func setup() {
        let center = UNUserNotificationCenter.current()

        let startAction = UNNotificationAction(
            identifier: recordAction,
            title: "⏺ Start Recording",
            options: .foreground
        )
        let dismissAction = UNNotificationAction(
            identifier: "dismiss",
            title: "Dismiss",
            options: []
        )
        let cancelAction = UNNotificationAction(
            identifier: cancelAutoRecordAction,
            title: "⏹ Cancel",
            options: [.destructive, .foreground]
        )

        let showInFinder = UNNotificationAction(
            identifier: showInFinderAction,
            title: "Show in Finder",
            options: []
        )

        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: sessionDoneCategory,
                actions: [showInFinder],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: meetingCategory,
                actions: [startAction, dismissAction],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: meetingCountdownCategory,
                actions: [cancelAction],
                intentIdentifiers: [],
                options: []
            ),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// `UNUserNotificationCenter.current()` raises an exception in a process
    /// without an app bundle, such as `swift test` running the pipeline. The
    /// app always runs from a bundle.
    private static var canUseNotificationCenter: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Post a one-shot notification with `sound = .default` and a fresh UUID
    /// identifier. Used for the idempotent "transcription complete"-style alerts.
    private static func postTransient(
        title: String,
        body: String,
        category: String? = nil,
        userInfo: [String: String] = [:]
    ) {
        guard canUseNotificationCenter else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let category { content.categoryIdentifier = category }
        content.userInfo = userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        ))
    }

    static func notifyDone(sessionName: String, sessionPath: String) {
        postTransient(
            title: "Transcription complete",
            body: "Session saved: \(sessionName)",
            category: sessionDoneCategory,
            userInfo: [sessionPathKey: sessionPath]
        )
    }

    /// Title and body for the launch notice after `RecordingRecovery`.
    static func recoveredContent(count: Int, sessionName: String?) -> (title: String, body: String) {
        let title = count == 1
            ? "Recovered 1 recording after an unexpected quit"
            : "Recovered \(count) recordings after an unexpected quit"
        let action = "Open it in History and press Transcribe when you want a transcript."
        let body = if count == 1, let sessionName { "\(sessionName). \(action)" } else { action }
        return (title, body)
    }

    /// One notice for all sessions recovered at launch. With one session, a
    /// click opens it in History, as a "Transcription complete" notice does.
    static func notifyRecovered(sessionPaths: [String], sessionName: String?) {
        guard !sessionPaths.isEmpty else { return }
        let content = recoveredContent(count: sessionPaths.count, sessionName: sessionName)
        let single = sessionPaths.count == 1 ? sessionPaths.first : nil
        postTransient(
            title: content.title,
            body: content.body,
            category: single == nil ? nil : sessionDoneCategory,
            userInfo: single.map { [sessionPathKey: $0] } ?? [:]
        )
    }

    static func notifyError(_ message: String) {
        postTransient(title: "Transcribeer error", body: message)
    }

    static func notifyScheduledBatch(count: Int) {
        let body = count == 1
            ? "Processed 1 recording from yesterday."
            : "Processed \(count) recordings from yesterday."
        postTransient(title: "Overnight transcriptions complete", body: body)
    }

    /// "Meeting in progress" prompt — offered while idle, with a Start Recording action.
    static func sendMeetingNotification(appName: String?) {
        let content = UNMutableNotificationContent()
        content.title = appName.map { "\($0) meeting in progress" } ?? "Meeting in progress"
        content.body = "No recording active — want to record this meeting?"
        content.categoryIdentifier = meetingCategory

        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: meetingIdentifier,
            content: content,
            trigger: nil
        ))
    }

    static func notifyMeetingAutoRecordStarted(appName: String?, title: String?) {
        let heading = appName.map { "Recording \($0) meeting" } ?? "Recording meeting"
        let body = if let title, !title.isEmpty { title } else { "Auto-record started." }
        postTransient(title: heading, body: body)
    }

    static func cancelMeetingNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [meetingIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [meetingIdentifier])
    }

    /// Post or update the "auto-recording in Ns…" countdown banner.
    /// Reuses the same identifier so subsequent calls replace the existing
    /// notification in place instead of stacking.
    static func showMeetingCountdown(secondsRemaining: Int, appName: String?, title: String?) {
        let content = UNMutableNotificationContent()
        let appSuffix = appName.map { " \($0)" } ?? ""
        content.title = "Auto-recording\(appSuffix) in \(secondsRemaining)s"
        content.body = if let title, !title.isEmpty {
            "\(title) — tap Cancel to skip."
        } else {
            "Tap Cancel to skip auto-record."
        }
        content.categoryIdentifier = meetingCountdownCategory
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(
            identifier: meetingCountdownIdentifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Silent audio while recording

    static func silentSourceIdentifier(_ source: SilentSource) -> String {
        "silent_audio." + source.rawValue
    }

    /// One notification per silent episode. A fixed identifier per source
    /// replaces, not stacks, a notification left from an earlier episode.
    static func notifySilentSource(_ source: SilentSource) {
        guard canUseNotificationCenter else { return }
        UNUserNotificationCenter.current().add(silentSourceRequest(source))
    }

    static func silentSourceRequest(_ source: SilentSource) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = source.notificationTitle
        content.body = source.notificationBody
        content.sound = .default
        content.categoryIdentifier = silentAudioCategory
        content.interruptionLevel = .timeSensitive
        return UNNotificationRequest(
            identifier: silentSourceIdentifier(source),
            content: content,
            trigger: nil
        )
    }

    static func removeSilentSourceNotification(_ source: SilentSource) {
        guard canUseNotificationCenter else { return }
        let center = UNUserNotificationCenter.current()
        let identifier = silentSourceIdentifier(source)
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    static func cancelMeetingCountdown() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [meetingCountdownIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [meetingCountdownIdentifier])
    }
}
