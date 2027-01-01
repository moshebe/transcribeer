import Foundation

/// One queued or running job, with the state that belongs to it alone:
/// progress, live text, detected language and cancel. Two jobs at once never
/// share these values.
@Observable @MainActor
final class ProcessingJob: Identifiable {
    enum Stage: Equatable {
        case transcription
        case summary
        /// An outline for an older session. Uses the summary's lane.
        case outline
        /// "Fix Speakers": speaker separation on this Mac.
        case speakers
        /// Speaker separation after a transcript was saved, on this Mac.
        case separation
    }

    enum Phase: Equatable {
        /// In the queue, not started.
        case waiting
        /// Has a place in its lane and runs.
        case running
        /// Started, finished one stage, and waits for a place for the next.
        case betweenStages
    }

    let item: QueuedSession
    nonisolated var id: UUID { item.id }
    var session: URL { item.session }

    /// Lower runs first. "Run next" gives a job a lower value.
    var order: Int
    var stage: Stage
    var phase: Phase = .waiting
    var isCancelling = false
    /// When the current stage started, for the elapsed time on screen.
    var stageStartedAt: Date?

    let transcription = TranscriptionRun()
    /// Summary text streamed so far while this job summarizes.
    var liveSummary = ""
    /// True while the transcriber runs for this job.
    var isTranscribing = false
    /// True while the summary streams for this job.
    var isSummarizing = false
    /// True while this job makes the outline and the description, after the
    /// summary is saved, or makes an outline for an older meeting.
    var isOutlining = false
    /// True while this job labels the speakers again ("Fix Speakers"), or
    /// separates them after the transcript was saved.
    var isFixingSpeakers = false
    /// Separation left after the transcript of this job was saved.
    var pendingSeparation: PendingSpeakerSeparation?
    /// Why a waiting job does not start yet; `nil` while it runs.
    var blockReason: LaneScheduler.BlockReason?

    /// The job's work. Cancelled by Stop.
    @ObservationIgnored var task: Task<PipelineRunner.CLIResult, Never>?
    /// Resumed when the scheduler gives the job a place for its next stage.
    @ObservationIgnored var placeWaiter: CheckedContinuation<Void, Never>?

    init(item: QueuedSession, order: Int) {
        self.item = item
        self.order = order
        stage = switch item.job.kind {
        case .summarize: .summary
        case .outline: .outline
        case .fixSpeakers: .speakers
        case .separateSpeakers: .separation
        case .recording, .transcribe: .transcription
        }
    }

    var isStarted: Bool { phase != .waiting }

    /// The lane of the current stage, from the job's own config and overrides.
    var lane: ProcessingLane {
        switch stage {
        case .transcription: .transcription(transcriptionBackend)
        case .summary, .outline: .summary(summaryBackend)
        case .speakers, .separation: .local
        }
    }

    /// A summary follows in this job.
    var plansSummary: Bool {
        switch item.job {
        case let .recording(summarize), let .separateSpeakers(summarize): summarize
        case .transcribe, .summarize, .outline, .fixSpeakers: false
        }
    }

    /// While the speaker separation waits for its place, show why: the
    /// recording, or other work on this Mac.
    func showSpeakerWait() {
        guard stage == .separation, phase != .running else { return }
        transcription.speakerStage = blockReason == .recording ? .waitingForRecording : .waitingForTurn
    }

    var transcriptionBackend: TranscriptionBackend {
        if case let .transcribe(_, backend?) = item.job, !backend.isEmpty {
            return TranscriptionBackend.from(backend)
        }
        return TranscriptionBackend.from(item.config.transcriptionBackend)
    }

    var summaryBackend: LLMBackend {
        if case let .summarize(_, overrides) = item.job, let backend = overrides.backend, !backend.isEmpty {
            return LLMBackend.from(backend)
        }
        return LLMBackend.from(item.config.llmBackend)
    }

    /// The pipeline phase this job shows when it is the only one running.
    var appState: AppState {
        switch stage {
        case .transcription, .speakers, .separation: .transcribing
        case .summary, .outline: .summarizing
        }
    }

    /// Give the job a place, or resume it when it waits for its next stage.
    func grantPlace() {
        phase = .running
        blockReason = nil
        stageStartedAt = Date()
        placeWaiter?.resume()
        placeWaiter = nil
    }
}
