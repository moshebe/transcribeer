import Testing
import UserNotifications
@testable import TranscribeerApp

struct CompletionOutcomeTests {
    @Test("Each outcome has an honest title", arguments: [
        (CompletionOutcome.recordingSaved, "Recording saved", false),
        (.transcriptReady, "Transcript ready", false),
        (.summaryReady, "Summary ready", false),
        (.summaryFailed, "Transcript ready, summary failed", true),
    ])
    func title(outcome: CompletionOutcome, title: String, isFailure: Bool) {
        #expect(outcome.title == title)
        #expect(outcome.isFailure == isFailure)
    }

    @Test("Body is the session name, then the first description line", arguments: [
        (nil, "Standup"),
        ("", "Standup"),
        ("  \n\n ", "Standup"),
        ("Plan the release.", "Standup\nPlan the release."),
        ("\n  Plan the release.  \nSecond line", "Standup\nPlan the release."),
        ("שָׁלוֹם לכולם", "Standup\nשָׁלוֹם לכולם"),
    ] as [(String?, String)])
    func body(description: String?, expected: String) {
        #expect(CompletionOutcome.notificationBody(sessionName: "Standup", description: description) == expected)
    }

    @Test("A long description is cut to the limit with an ellipsis")
    func longDescriptionIsCut() {
        let text = String(repeating: "a", count: 300)
        let body = CompletionOutcome.notificationBody(sessionName: "S", description: text)
        let line = String(body.dropFirst(2))
        #expect(line.count == CompletionOutcome.descriptionLimit)
        #expect(line.hasSuffix("…"))
    }

    @Test("A description at the limit is not cut")
    func descriptionAtLimitIsKept() {
        let text = String(repeating: "a", count: CompletionOutcome.descriptionLimit)
        #expect(CompletionOutcome.notificationBody(sessionName: "S", description: text) == "S\n" + text)
    }

    @Test("The cut never splits a Hebrew letter from its points")
    func hebrewCutKeepsGraphemes() {
        // "שָׁ" is one Character: a letter, a shin dot and a qamats.
        let pointed = "שָׁ"
        #expect(pointed.count == 1)
        #expect(pointed.unicodeScalars.count == 3)
        let text = String(repeating: pointed, count: 200)

        let body = CompletionOutcome.notificationBody(sessionName: "S", description: text)
        let line = String(body.dropFirst(2).dropLast())

        #expect(line.count == CompletionOutcome.descriptionLimit - 1)
        #expect(line.allSatisfy { $0 == Character(pointed) })
        #expect(line.unicodeScalars.count == 3 * line.count)
    }

    @Test("Hidden previews show a placeholder, not the description")
    func hiddenPreviewsPlaceholder() {
        let category = NotificationManager.sessionDoneCategoryDefinition(actions: [])
        #expect(category.identifier == NotificationManager.sessionDoneCategory)
        #expect(category.hiddenPreviewsBodyPlaceholder == NotificationManager.sessionDoneHiddenPreviewBody)
        #expect(category.options.contains(.hiddenPreviewsShowTitle))
    }
}
