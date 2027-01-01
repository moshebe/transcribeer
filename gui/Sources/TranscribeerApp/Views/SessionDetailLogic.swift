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
        var work = StageWork.none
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

    /// What an empty Summary or Transcript tab says, and its button. Work in
    /// progress comes first, so no button can start the same work twice.
    static func message(_ input: MessageInput) -> Message {
        workMessage(input) ?? idleMessage(input)
    }

    private static func workMessage(_ input: MessageInput) -> Message? {
        let isSummary = input.stage == .summarization
        return switch input.work {
        case .none:
            nil
        case .recording:
            Message(title: "Recording now", detail: "The transcript starts after you stop.", action: .none)
        case .savingRecording:
            Message(title: "Saving the recording", detail: "The audio is ready in a moment.", action: .wait)
        case .awaitingAnswer:
            Message(
                title: "Recording saved",
                detail: "Answer the question about this recording to continue.",
                action: .none,
            )
        case .running:
            Message(
                title: isSummary ? "Writing the summary" : "Starting the transcription",
                detail: isSummary ? "The text shows here as it arrives." : "The first lines show here in a moment.",
                action: .wait,
            )
        case .waiting(let ahead):
            Message(
                title: ahead == 0 ? "Next in the queue" : "Waiting, \(ahead) ahead",
                detail: "It starts when the work before it ends.",
                action: .removeFromQueue,
                buttonTitle: "Remove from Queue",
            )
        case .waitingForPlace:
            Message(title: "The summary is next", detail: "It starts when a place is free.", action: .wait)
        case .transcriptFirst:
            Message(
                title: "The transcript comes first",
                detail: "A summary is possible when the transcript is ready.",
                action: .wait,
            )
        case .speakersFirst:
            Message(
                title: "The summary comes after the speakers",
                detail: "It is written when the speakers of the transcript are separated.",
                action: .wait,
            )
        }
    }

    private static func idleMessage(_ input: MessageInput) -> Message {
        let isSummary = input.stage == .summarization
        let action: Message.Action = if input.canRun {
            .run
        } else if isSummary, input.canTranscribe {
            .transcribe
        } else {
            .none
        }
        if let failure = input.failure {
            return Message(
                title: isSummary ? "The summary failed" : "The transcription failed",
                detail: failure,
                action: action,
                buttonTitle: action == .transcribe ? "Transcribe" : "Try Again",
                isFailure: true,
            )
        }
        switch action {
        case .run:
            return Message(
                title: isSummary ? "No summary yet" : "No transcript yet",
                detail: isSummary ? "The transcript is ready." : "The recording is saved.",
                action: .run,
                buttonTitle: isSummary ? "Summarize" : "Transcribe",
            )
        case .transcribe:
            return Message(
                title: "No summary yet",
                detail: "A summary needs a transcript first.",
                action: .transcribe,
                buttonTitle: "Transcribe",
            )
        case .removeFromQueue, .wait, .none:
            return Message(
                title: isSummary ? "No summary" : "No transcript",
                detail: "This session has no audio to transcribe.",
                action: .none,
            )
        }
    }
}
