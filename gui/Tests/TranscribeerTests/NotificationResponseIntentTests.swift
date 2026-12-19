import Testing
import UserNotifications
@testable import TranscribeerApp

private typealias Notifications = NotificationManager

struct NotificationResponseIntentTests {
    @Test(
        "A notification response maps to the right intent",
        arguments: [
            // Meeting prompt: the Record button and a body click both record.
            (Notifications.recordAction, Notifications.meetingCategory, Notifications.ResponseIntent.record),
            (UNNotificationDefaultActionIdentifier, NotificationManager.meetingCategory, .record),
            ("dismiss", NotificationManager.meetingCategory, .none),
            (UNNotificationDismissActionIdentifier, NotificationManager.meetingCategory, .none),
            // Countdown: recording is already queued; only Cancel acts.
            (Notifications.cancelAutoRecordAction, Notifications.meetingCountdownCategory, .cancelAutoRecord),
            (UNNotificationDefaultActionIdentifier, NotificationManager.meetingCountdownCategory, .none),
            // Status notifications ("Transcription complete", errors) have no
            // category. A body click must never start a recording.
            (UNNotificationDefaultActionIdentifier, "", .none),
            // An action in a category that does not own it does nothing.
            (Notifications.recordAction, "", .none),
            (Notifications.recordAction, Notifications.meetingCountdownCategory, .none),
            (Notifications.cancelAutoRecordAction, Notifications.meetingCategory, .none),
            // Silent-audio warning: arrives during a recording. No click on it
            // may start or stop one.
            (UNNotificationDefaultActionIdentifier, Notifications.silentAudioCategory, .none),
            (UNNotificationDismissActionIdentifier, Notifications.silentAudioCategory, .none),
            (Notifications.recordAction, Notifications.silentAudioCategory, .none),
            (Notifications.cancelAutoRecordAction, Notifications.silentAudioCategory, .none),
        ]
    )
    func intent(action: String, category: String, expected: NotificationManager.ResponseIntent) {
        #expect(NotificationManager.intent(actionIdentifier: action, categoryIdentifier: category) == expected)
    }
}
