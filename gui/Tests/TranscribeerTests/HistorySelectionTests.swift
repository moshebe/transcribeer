import Foundation
import Testing
@testable import TranscribeerApp

struct HistorySelectionTests {
    private let session = URL(fileURLWithPath: "/tmp/history-selection")
    private static let recording = AppState.recording(startTime: Date(timeIntervalSince1970: 0))

    @Test("The start of a recording selects its session", arguments: [AppState.idle, .transcribing, .error("x")])
    func recordingStarts(old: AppState) {
        #expect(HistorySelection.afterStateChange(from: old, to: Self.recording, currentSession: session)
            == session.path)
    }

    @Test("Jobs that change their stage leave the selection alone", arguments: [
        (AppState.transcribing, AppState.summarizing),
        (.summarizing, .idle),
        (.idle, .transcribing),
        (recording, .transcribing),
        (.summarizing, .done(sessionPath: "/tmp/x", outcome: .summaryReady)),
    ])
    func jobsChange(old: AppState, new: AppState) {
        #expect(HistorySelection.afterStateChange(from: old, to: new, currentSession: session) == nil)
    }
}
