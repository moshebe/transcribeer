import Foundation
import Testing
import UserNotifications
@testable import TranscribeerApp

@MainActor
struct CompletionActionTests {
    private let path = "/tmp/sessions/2026-12-20-1000"

    private struct Effects {
        var historyOpened = 0
        var revealed: [URL] = []
    }

    private func run(_ action: CompletionAction, focus: HistoryFocus) -> Effects {
        var effects = Effects()
        action.perform(
            focus: focus,
            openHistoryWindow: { effects.historyOpened += 1 },
            reveal: { effects.revealed.append($0) }
        )
        return effects
    }

    @Test("The main completion action opens History, not Finder")
    func primaryOpensHistory() {
        #expect(CompletionAction.primary(sessionPath: path) == .openInHistory(sessionPath: path))
    }

    @Test("The secondary completion action shows the folder in Finder")
    func secondaryShowsInFinder() {
        #expect(CompletionAction.secondary(sessionPath: path) == .showInFinder(sessionPath: path))
    }

    @Test("Open in History selects the session and opens the window, without Finder")
    func openInHistoryEffects() {
        let focus = HistoryFocus()
        let effects = run(.primary(sessionPath: path), focus: focus)

        #expect(effects.historyOpened == 1)
        #expect(effects.revealed.isEmpty)
        #expect(focus.take() == path)
    }

    @Test("Show in Finder reveals the folder and leaves History alone")
    func showInFinderEffects() {
        let focus = HistoryFocus()
        let effects = run(.secondary(sessionPath: path), focus: focus)

        #expect(effects.historyOpened == 0)
        #expect(effects.revealed == [URL(fileURLWithPath: path)])
        #expect(focus.take() == nil)
    }

    @Test("A focus request is handed out once")
    func focusIsOneShot() {
        let focus = HistoryFocus()
        focus.request(sessionPath: path)

        #expect(focus.take() == path)
        #expect(focus.take() == nil)
    }

    // MARK: - Notification routing

    private static func intent(
        action: String,
        category: String = NotificationManager.sessionDoneCategory,
        userInfo: [AnyHashable: Any]
    ) -> NotificationManager.ResponseIntent {
        NotificationManager.intent(actionIdentifier: action, categoryIdentifier: category, userInfo: userInfo)
    }

    @Test("A click on 'Transcription complete' opens the session in History")
    func notificationClickOpensHistory() {
        let intent = Self.intent(
            action: UNNotificationDefaultActionIdentifier,
            userInfo: [NotificationManager.sessionPathKey: path]
        )
        #expect(intent == .completion(.openInHistory(sessionPath: path)))
    }

    @Test("The 'Show in Finder' button reveals the folder")
    func notificationButtonShowsInFinder() {
        let intent = Self.intent(
            action: NotificationManager.showInFinderAction,
            userInfo: [NotificationManager.sessionPathKey: path]
        )
        #expect(intent == .completion(.showInFinder(sessionPath: path)))
    }

    @Test("Without a session path, a completion notification does nothing")
    func notificationWithoutPath() {
        #expect(Self.intent(action: UNNotificationDefaultActionIdentifier, userInfo: [:]) == .none)
        #expect(Self.intent(
            action: UNNotificationDefaultActionIdentifier,
            userInfo: [NotificationManager.sessionPathKey: ""]
        ) == .none)
    }

    @Test("Dismissing a completion notification does nothing")
    func notificationDismiss() {
        let intent = Self.intent(
            action: UNNotificationDismissActionIdentifier,
            userInfo: [NotificationManager.sessionPathKey: path]
        )
        #expect(intent == .none)
    }

    @Test("A session path in another category never triggers a completion action")
    func otherCategoryIgnoresPath() {
        let intent = Self.intent(
            action: NotificationManager.showInFinderAction,
            category: "",
            userInfo: [NotificationManager.sessionPathKey: path]
        )
        #expect(intent == .none)
    }
}
