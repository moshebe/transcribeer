import CaptureCore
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
    /// Recording finished ("Summary ready" and so on). Carries the session
    /// path in `userInfo`.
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
    /// prompt. Status notifications (errors, warnings) and
    /// the countdown body (recording is already queued) do nothing.
    ///
    /// A click on the "done" notification opens the session in History. Its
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
            title: "Start Recording",
            options: .foreground
        )
        let dismissAction = UNNotificationAction(
            identifier: "dismiss",
            title: "Dismiss",
            options: []
        )
        let cancelAction = UNNotificationAction(
            identifier: cancelAutoRecordAction,
            title: "Cancel",
            options: [.destructive, .foreground]
        )

        let showInFinder = UNNotificationAction(
            identifier: showInFinderAction,
            title: FinderReveal.label,
            options: []
        )

        center.setNotificationCategories([
            sessionDoneCategoryDefinition(actions: [showInFinder]),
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

    /// Shown on the lock screen in place of the body when the user hides
    /// notification previews. The body holds the meeting description.
    static let sessionDoneHiddenPreviewBody = "Meeting processed"

    /// The body (session name, description) follows the system "Show
    /// previews" setting; the title names only the outcome and stays visible.
    static func sessionDoneCategoryDefinition(actions: [UNNotificationAction]) -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: sessionDoneCategory,
            actions: actions,
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: sessionDoneHiddenPreviewBody,
            options: [.hiddenPreviewsShowTitle]
        )
    }

    static func notifyDone(
        outcome: CompletionOutcome,
        sessionName: String,
        description: String?,
        sessionPath: String
    ) {
        postTransient(
            title: outcome.title,
            body: CompletionOutcome.notificationBody(sessionName: sessionName, description: description),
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

    /// The estimated cost of the month passed the user's limit.
    static func notifyUsageLimit(spent: String, limit: String) {
        postTransient(
            title: "Monthly limit reached",
            body: "Estimated cost this month: \(spent). Your limit: \(limit). "
                + "Transcribeer asks before the next paid run.",
        )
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

    // MARK: - Low disk space while recording

    static func lowDiskBody(minutesLeft: Int) -> String {
        switch minutesLeft {
        case ..<1: "Low disk space: less than a minute of recording left."
        case 1: "Low disk space: about 1 minute of recording left."
        default: "Low disk space: about \(minutesLeft) minutes of recording left."
        }
    }

    static func notifyLowDisk(minutesLeft: Int) {
        postTransient(title: "Low disk space", body: lowDiskBody(minutesLeft: minutesLeft))
    }

    static func notifyLowDiskStopped() {
        postTransient(
            title: "Recording stopped: disk almost full",
            body: "Less than \(DiskSpacePolicy.stopBelowBytes / 1_000_000) MB free. "
                + "Transcribeer stopped the recording and is saving it."
        )
    }

    // MARK: - Failed writes while recording

    static func notifyWriteFailureStopped() {
        guard canUseNotificationCenter else { return }
        UNUserNotificationCenter.current().add(writeFailureStoppedRequest())
    }

    static func writeFailureStoppedRequest() -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Recording stopped: audio could not be saved"
        content.body = "Transcribeer could not save audio to the sessions folder for "
            + "\(Int(WriteFailureGuard.stopAfterSeconds)) seconds. The drive may be removed or full. "
            + "Audio saved before that is on the drive. If you removed it, connect it and open "
            + "Transcribeer again to recover the recording."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    }

    static func notifyUnconvertibleSource(_ source: String) {
        guard canUseNotificationCenter else { return }
        UNUserNotificationCenter.current().add(unconvertibleSourceRequest(source))
    }

    static func unconvertibleSourceRequest(_ source: String) -> UNNotificationRequest {
        let name = source == WriteHealthMonitor.micSource ? "microphone" : "meeting audio"
        let content = UNMutableNotificationContent()
        content.title = "The \(name) is not being saved"
        content.body = "Transcribeer cannot use the new format of the \(name) after a device change. "
            + "The recording continues with the other audio. To try again, stop and start the recording."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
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
