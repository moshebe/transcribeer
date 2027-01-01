import Foundation

/// What the pipeline does for one stage of one session right now.
enum StageWork: Equatable {
    case none
    case recording
    /// The recording ended and its audio is not ready yet.
    case savingRecording
    /// The post-recording question for this session has no answer yet.
    case awaitingAnswer
    /// This stage runs.
    case running
    /// This stage is in the queue, behind `ahead` other jobs.
    case waiting(ahead: Int)
    /// The transcript is done and the summary waits for a free place.
    case waitingForPlace
    /// The summary has no text to read before the transcript is done.
    case transcriptFirst
    /// The transcript is saved; the summary follows when its speakers are separated.
    case speakersFirst
}

extension PipelineRunner {
    func work(on stage: PipelineStage, for session: URL) -> StageWork {
        func isSame(_ other: URL?) -> Bool {
            other?.standardizedFileURL.path == session.standardizedFileURL.path
        }
        if recordingLaneSessions.contains(where: isSame) {
            if isAwaitingRecordingAnswer, isSame(currentSession) { return .awaitingAnswer }
            return state.isRecording && isSame(currentSession) ? .recording : .savingRecording
        }

        let isSummary = stage == .summarization
        // A started job owns its session until it ends. Its current stage says
        // which tab runs; a job that waits for a recording to end counts too.
        if let job = runningJob(for: session) {
            switch job.stage {
            case .summary:
                // The summary is saved and only the description is made.
                guard isSummary, !job.isOutlining else { return .none }
                return job.phase == .betweenStages ? .waitingForPlace : .running
            case .transcription: return isSummary ? .transcriptFirst : .running
            // An outline job changes neither tab: the summary and the
            // transcript stay readable while it runs.
            case .outline: return .none
            case .speakers: return isSummary ? .none : .running
            case .separation:
                guard isSummary else { return .running }
                return job.plansSummary ? .speakersFirst : .none
            }
        }

        let waiting = waitingJobs
        let transcriptKinds: [QueuedSession.Job.Kind] = [.recording, .transcribe]
        func position(_ kinds: [QueuedSession.Job.Kind]) -> Int? {
            waiting.firstIndex { isSame($0.session) && kinds.contains($0.item.job.kind) }
        }
        // Every started job is ahead of every waiting one.
        if let index = position(isSummary ? [.summarize] : transcriptKinds) {
            return .waiting(ahead: index + runningJobs.count)
        }
        return isSummary && position(transcriptKinds) != nil ? .transcriptFirst : .none
    }
}
