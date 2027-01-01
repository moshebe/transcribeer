import Foundation
import Testing
@testable import TranscribeerApp

struct SessionDetailLogicTests {
    // MARK: - Progress row

    @Test("Progress row shows only for the session that is being transcribed",
          arguments: [
              (true, true, false, true),
              (true, false, true, true),
              (true, false, false, false),
              (false, true, false, false),
              (false, false, true, false),
              (false, true, true, false),
          ])
    func progressRow(thisSession: Bool, hasProgress: Bool, modelBusy: Bool, expected: Bool) {
        let shows = SessionDetailLogic.showsProgressRow(
            isTranscribingThisSession: thisSession,
            hasProgress: hasProgress,
            isModelBusy: modelBusy,
        )
        #expect(shows == expected)
    }

    // MARK: - First-run labels

    @Test("A session with no transcript says Transcribe")
    func transcribeTitle() {
        #expect(SessionDetailLogic.transcribeTitle(hasTranscript: false) == "Transcribe")
        #expect(SessionDetailLogic.transcribeTitle(hasTranscript: true) == "Re-transcribe")
    }

    // MARK: - Tabs with no text

    private typealias Input = SessionDetailLogic.MessageInput

    @Test("An empty tab offers the step that fills it")
    func emptyTabs() {
        let transcript = SessionDetailLogic.message(Input(stage: .transcription))
        #expect(transcript.action == .run)
        #expect(transcript.buttonTitle == "Transcribe")

        let summary = SessionDetailLogic.message(Input(stage: .summarization))
        #expect(summary.action == .run)
        #expect(summary.buttonTitle == "Summarize")

        let needsTranscript = SessionDetailLogic.message(Input(stage: .summarization, canRun: false))
        #expect(needsTranscript.action == .transcribe)
    }

    @Test("A session with no audio and no transcript offers nothing", arguments: [
        PipelineStage.transcription, .summarization,
    ])
    func nothingToRun(stage: PipelineStage) {
        let message = SessionDetailLogic.message(Input(stage: stage, canRun: false, canTranscribe: false))
        #expect(message.action == .none)
    }

    @Test("A waiting session says how many are ahead")
    func queued() {
        #expect(SessionDetailLogic.message(Input(stage: .transcription, work: .waiting(ahead: 0))).title
            == "Next in the queue")
        let third = SessionDetailLogic.message(Input(stage: .transcription, work: .waiting(ahead: 2)))
        #expect(third.title == "Waiting, 2 ahead")
        #expect(third.action == .removeFromQueue)
    }

    @Test("Work in progress never offers a button that starts it again", arguments: [
        StageWork.recording, .savingRecording, .awaitingAnswer, .running, .waitingForPlace, .transcriptFirst,
    ])
    func noSecondStart(work: StageWork) {
        for stage in PipelineStage.allCases {
            let message = SessionDetailLogic.message(Input(stage: stage, work: work, canRun: false))
            #expect(message.action == .wait || message.action == .none)
            #expect(!message.detail.contains("no audio"))
        }
    }

    @Test("A failure shows its reason, until the stage runs again")
    func failed() {
        let failed = SessionDetailLogic.message(Input(stage: .summarization, failure: "No API key"))
        #expect(failed.isFailure)
        #expect(failed.detail == "No API key")
        #expect(failed.buttonTitle == "Try Again")

        let running = SessionDetailLogic.message(Input(stage: .summarization, work: .running, failure: "No API key"))
        #expect(running.action == .wait)
        #expect(!running.isFailure)
    }

    @Test("A failure shows its reason also when the stage cannot run now")
    func failedAndBlocked() {
        let summary = SessionDetailLogic.message(Input(stage: .summarization, failure: "No API key", canRun: false))
        #expect(summary.detail == "No API key")
        #expect(summary.action == .transcribe)

        let transcript = SessionDetailLogic.message(
            Input(stage: .transcription, failure: "Broken file", canRun: false, canTranscribe: false),
        )
        #expect(transcript.detail == "Broken file")
        #expect(transcript.action == .none)
    }

    // MARK: - Detected language chip

    @Test("Auto-detect asks for the language auto, not the Settings language")
    func autoDetectSendsAuto() {
        #expect(DetectedLanguageChip.Choice.autoDetect.request.language == "auto")
        #expect(DetectedLanguageChip.Choice.hebrew.request.language == "he")
        #expect(DetectedLanguageChip.Choice.english.request.language == "en")
    }
}
