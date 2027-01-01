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

    // MARK: - Tabs with no text

    struct MessageInput {
        var stage: PipelineStage
        var isRunning = false
        /// 1-based place in the processing queue.
        var queuePosition: Int?
        /// Why the last run of this stage failed.
        var failure: String?
        /// This stage has what it needs to run.
        var canRun = true
        var canTranscribe = true
    }

    struct Message: Equatable {
        enum Action: Equatable { case run, transcribe, removeFromQueue, wait, none }

        let title: String
        let detail: String
        var action: Action
        var buttonTitle = ""
        var isFailure = false
    }

    /// What an empty Summary or Transcript tab says, and its button.
    static func message(_ input: MessageInput) -> Message {
        let isSummary = input.stage == .summarization
        if input.isRunning {
            return Message(
                title: isSummary ? "Writing the summary" : "Starting the transcription",
                detail: isSummary ? "The text shows here as it arrives." : "The first lines show here in a moment.",
                action: .wait,
            )
        }
        if let position = input.queuePosition {
            return Message(
                title: position == 1 ? "Next in the queue" : "Waiting, \(position - 1) ahead",
                detail: "It starts when the work before it ends.",
                action: .removeFromQueue,
                buttonTitle: "Remove from Queue",
            )
        }
        if let failure = input.failure, input.canRun {
            return Message(
                title: isSummary ? "The summary failed" : "The transcription failed",
                detail: failure,
                action: .run,
                buttonTitle: "Try Again",
                isFailure: true,
            )
        }
        if input.canRun {
            return Message(
                title: isSummary ? "No summary yet" : "No transcript yet",
                detail: isSummary ? "The transcript is ready." : "The recording is saved.",
                action: .run,
                buttonTitle: isSummary ? "Summarize" : "Transcribe",
            )
        }
        if isSummary, input.canTranscribe {
            return Message(
                title: "No summary yet",
                detail: "A summary needs a transcript first.",
                action: .transcribe,
                buttonTitle: "Transcribe",
            )
        }
        return Message(
            title: isSummary ? "No summary" : "No transcript",
            detail: "This session has no audio to transcribe.",
            action: .none,
        )
    }
}
