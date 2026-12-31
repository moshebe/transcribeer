import Foundation
import Testing
@testable import TranscribeerApp

struct ProcessingCancelTests {
    @Test(arguments: [
        (AppState.transcribing, "Cancel Transcription"),
        (.summarizing, "Cancel Summary"),
        (.idle, nil),
        (.recording(startTime: Date(timeIntervalSince1970: 0)), nil),
        (.awaitingPostRecordingChoice, nil),
        (.done(sessionPath: "/tmp/s", outcome: .summaryReady), nil),
    ] as [(AppState, String?)])
    func title(state: AppState, expected: String?) {
        #expect(ProcessingCancel.title(for: state) == expected)
    }

    @Test(arguments: [
        (AppState.transcribing, nil, false),
        (.transcribing, 0.0, false),
        (.transcribing, 0.19, false),
        (.transcribing, 0.2, true),
        (.transcribing, 0.9, true),
        (.summarizing, 0.9, false),
        (.idle, 0.9, false),
    ] as [(AppState, Double?, Bool)])
    func needsConfirmation(state: AppState, progress: Double?, expected: Bool) {
        #expect(ProcessingCancel.needsConfirmation(state: state, progress: progress) == expected)
    }
}
