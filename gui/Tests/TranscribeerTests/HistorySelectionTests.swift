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

    @Test("The selected session shows the recording page while it records")
    func recordingPage() {
        let page = HistorySelection.recordingPage(Self.recording, session: session, selected: session.path)
        #expect(page == .init(session: session, startedAt: Date(timeIntervalSince1970: 0)))
    }

    @Test("Another selection, or the end of the recording, shows no recording page")
    func noRecordingPage() {
        #expect(HistorySelection.recordingPage(Self.recording, session: session, selected: "/tmp/x")
            == nil)
        #expect(HistorySelection.recordingPage(.transcribing, session: session, selected: session.path)
            == nil)
        #expect(HistorySelection.recordingPage(Self.recording, session: nil, selected: session.path)
            == nil)
    }

    @MainActor
    @Test("Discard does nothing while no recording runs, and skips other sessions")
    func discardGuards() {
        let runner = PipelineRunner()
        runner.discardRecording()
        #expect(runner.discardRequestedSession == nil)

        let logger = SessionLogger(logPath: FileManager.default.temporaryDirectory.appendingPathComponent("x.log"))
        runner.discardRequestedSession = URL(fileURLWithPath: "/tmp/other")
        #expect(!runner.discardIfRequested(session, logger: logger))
        #expect(runner.discardRequestedSession != nil)
    }
}
