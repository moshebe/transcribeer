import Foundation

/// Pure display rules for `SessionDetailView`. They live here so tests can
/// check them without a view.
enum SessionDetailLogic {
    /// The progress row belongs to the session that is being transcribed.
    /// Other sessions do not show it, even while the runner is busy.
    static func showsProgressRow(
        isTranscribingThisSession: Bool,
        hasProgress: Bool,
        isModelBusy: Bool,
    ) -> Bool {
        isTranscribingThisSession && (hasProgress || isModelBusy)
    }

    /// "Transcribe" before the first transcript, "Re-transcribe" after it.
    static func transcribeTitle(hasTranscript: Bool) -> String {
        hasTranscript ? "Re-transcribe" : "Transcribe"
    }

    /// "Summarize" before the first summary, "Regenerate" after it.
    static func summarizeTitle(hasSummary: Bool, isSummarizing: Bool) -> String {
        if isSummarizing { return "Stop" }
        return hasSummary ? "Regenerate" : "Summarize"
    }

    /// Help text for the summary button. A disabled button says why.
    static func summarizeHelp(hasSummary: Bool, isSummarizing: Bool, canSummarize: Bool) -> String {
        if isSummarizing { return "Stop the current summarization" }
        if !canSummarize { return "Transcribe first" }
        return hasSummary
            ? "Regenerate summary with the options below"
            : "Summarize with the options below"
    }
}
