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
    /// The summary has no text to read before the transcript is done.
    case transcriptFirst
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
        if isSame(isSummary ? summarizingSession : transcribingSession) { return .running }

        func position(_ kinds: [QueuedSession.Job.Kind]) -> Int? {
            processingQueue.firstIndex { isSame($0.session) && kinds.contains($0.job.kind) }
        }
        // The job that runs is ahead of every waiting one.
        let running = processingItem == nil ? 0 : 1
        let transcriptKinds: [QueuedSession.Job.Kind] = [.recording, .transcribe]
        if let index = position(isSummary ? [.summarize] : transcriptKinds) {
            return .waiting(ahead: index + running)
        }
        // A job that runs for this session but has not reached this stage yet,
        // for example while it waits for a recording to end.
        let ownKind = processingItem.flatMap { isSame($0.session) ? $0.job.kind : nil }
        let runsTranscript = ownKind.map(transcriptKinds.contains) ?? false
        if isSummary {
            if ownKind == .summarize { return .running }
            return runsTranscript || position(transcriptKinds) != nil ? .transcriptFirst : .none
        }
        return runsTranscript && transcribingSession == nil && !isSame(summarizingSession) ? .running : .none
    }
}
