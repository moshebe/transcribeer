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

    @Test("A session with no summary says Summarize")
    func summarizeTitle() {
        #expect(SessionDetailLogic.summarizeTitle(hasSummary: false, isSummarizing: false) == "Summarize")
        #expect(SessionDetailLogic.summarizeTitle(hasSummary: true, isSummarizing: false) == "Regenerate")
        #expect(SessionDetailLogic.summarizeTitle(hasSummary: false, isSummarizing: true) == "Cancel")
    }

    @Test("A disabled summary button says Transcribe first")
    func summarizeHelpWithoutTranscript() {
        let help = SessionDetailLogic.summarizeHelp(hasSummary: false, isSummarizing: false, canSummarize: false)
        #expect(help == "Transcribe first")
    }

    // MARK: - Detected language chip

    @Test("Auto-detect asks for the language auto, not the Settings language")
    func autoDetectSendsAuto() {
        #expect(DetectedLanguageChip.Choice.autoDetect.request.language == "auto")
        #expect(DetectedLanguageChip.Choice.hebrew.request.language == "he")
        #expect(DetectedLanguageChip.Choice.english.request.language == "en")
    }
}
