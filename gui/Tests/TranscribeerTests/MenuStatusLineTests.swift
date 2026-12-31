import Foundation
import Testing
@testable import TranscribeerApp

struct MenuStatusLineTests {
    @Test(arguments: [
        (AppState.idle, nil, nil),
        (.recording(startTime: Date(timeIntervalSince1970: 0)), nil, nil),
        (.transcribing, nil, "Transcribing…"),
        (.transcribing, 0.42, "Transcribing… 42%"),
        (.summarizing, nil, "Summarizing…"),
        (.awaitingPostRecordingChoice, nil, "Recording saved — choose action"),
        (.awaitingLongRecordingConfirmation, nil, "Long recording — confirm summarization"),
        (.done(sessionPath: "/tmp/s", outcome: .summaryReady), nil, "Summary ready"),
        (.error("Microphone access denied"), nil, "Microphone access denied"),
    ] as [(AppState, Double?, String?)])
    func title(state: AppState, progress: Double?, expected: String?) {
        #expect(MenuStatusLine.forState(state, progress: progress)?.title == expected)
    }

    /// VoiceOver reads emoji by name, so no status row may start with one.
    @Test(arguments: [
        AppState.transcribing, .summarizing, .awaitingPostRecordingChoice,
        .awaitingLongRecordingConfirmation, .done(sessionPath: "/tmp/s", outcome: .summaryReady), .error("x"),
    ])
    func titleHasNoEmoji(state: AppState) throws {
        let line = try #require(MenuStatusLine.forState(state, progress: 0.5))
        #expect(!line.title.unicodeScalars.contains { $0.properties.isEmojiPresentation })
        #expect(!line.symbol.isEmpty)
    }

    @Test(arguments: SilentSource.allCases)
    func silentSourceMenuTextHasNoSymbolPrefix(source: SilentSource) {
        #expect(source.menuText.first?.isLetter == true)
    }
}
