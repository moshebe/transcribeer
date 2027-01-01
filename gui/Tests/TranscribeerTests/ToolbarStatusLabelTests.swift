import Foundation
import Testing
@testable import TranscribeerApp

struct ToolbarStatusLabelTests {
    /// Only the prompt states show a button; every other state is a plain
    /// status, so it must not get the glass frame of a toolbar button.
    @Test(arguments: [
        (AppState.idle, false),
        (.recording(startTime: Date(timeIntervalSince1970: 0)), false),
        (.transcribing, false),
        (.summarizing, false),
        (.done(sessionPath: "/tmp/s", outcome: .recordingSaved), false),
        (.done(sessionPath: "/tmp/s", outcome: .summaryFailed), false),
        (.error("Transcription failed"), false),
        (.awaitingPostRecordingChoice, true),
        (.awaitingLongRecordingConfirmation, true),
    ] as [(AppState, Bool)])
    func showsButton(state: AppState, expected: Bool) {
        #expect(ToolbarStatusLabel.showsButton(for: state) == expected)
    }
}
