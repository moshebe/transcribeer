import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

struct PendingPromptTests {
    @Test(arguments: [
        (AppState.awaitingPostRecordingChoice, "Choose Action…"),
        (.awaitingLongRecordingConfirmation, "Confirm Summary…"),
        (.idle, nil),
        (.transcribing, nil),
        (.done(sessionPath: "/tmp/s", outcome: .summaryReady), nil),
    ] as [(AppState, String?)])
    func buttonTitle(state: AppState, expected: String?) {
        #expect(PendingPrompt.buttonTitle(for: state) == expected)
    }

    @Test func shortcutHelp() {
        #expect(PostRecordingSheet.shortcutHelp(.defaultAction) == "Press Return")
        #expect(PostRecordingSheet.shortcutHelp(.cancelAction) == "Press Esc")
        #expect(PostRecordingSheet.shortcutHelp(nil) == nil)
    }
}
