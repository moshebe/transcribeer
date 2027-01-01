import Foundation
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "pipeline-queue")

/// One unit of transcription / summarization work, with the config it runs
/// under. Every job that uses the transcription service or the summarizer
/// goes through the queue, which limits how many run at once.
struct QueuedSession: Identifiable {
    enum Job {
        /// A finished recording. What to do with it was decided when the
        /// recording stopped (post-recording prompt, long-recording check),
        /// so the job itself never waits for the user.
        case recording(summarize: Bool)
        /// Re-transcribe from history or the nightly batch.
        case transcribe(languageOverride: String?, backendOverride: String?)
        /// Re-summarize from history or the nightly batch.
        case summarize(profile: String?, overrides: PipelineRunner.SummarizeOverrides)
        /// Make `outline.json` for an older session from its transcript
        /// (Settings → Summarization → Older meetings).
        case outline
        /// Label the speakers of the transcript again on this Mac ("Fix Speakers").
        case fixSpeakers
        /// Separation left from before a quit (`PendingSpeakerSeparation`),
        /// then the planned summary when `summarize`.
        case separateSpeakers(summarize: Bool)

        enum Kind { case recording, transcribe, summarize, outline, fixSpeakers, separateSpeakers }

        var kind: Kind {
            switch self {
            case .recording: .recording
            case .transcribe: .transcribe
            case .summarize: .summarize
            case .outline: .outline
            case .fixSpeakers: .fixSpeakers
            case .separateSpeakers: .separateSpeakers
            }
        }

        /// A recording job transcribes too, so it and a transcribe job of one
        /// session are duplicates: both would pay for the same transcription.
        var duplicateKind: Kind {
            kind == .recording ? .transcribe : kind
        }
    }

    let id = UUID()
    let session: URL
    let config: AppConfig
    let job: Job
    /// Prompt profile of a recording's summary, fixed when it was queued:
    /// the next recording may change the runner's value meanwhile.
    var promptProfile: String?
    /// A `.summarize` job that resumes the planned summary of a job from
    /// before a quit (`PendingSpeakerSeparation`).
    var resumesPlannedSummary = false
    /// An `.outline` job the user started with "Make a New Outline…" on an
    /// outline they edited, after they confirmed: it may replace the edit.
    var replacesEditedOutline = false
    /// Receives the result of history jobs. Called exactly once: when the job
    /// finishes, or with "Cancelled" when it is removed from the queue.
    var completion: ((PipelineRunner.CLIResult) -> Void)?
}

// MARK: - Processing queue

/// Back-to-back meetings: a recording can start while earlier ones are still
/// being processed. Jobs run in parallel, oldest first, up to the limit of
/// each lane (`ConcurrencyLimits`). Work on this Mac runs one at a time and
/// waits while a recording is in progress, so it doesn't compete with the
/// live call for CPU and the Neural Engine; cloud work carries on.
extension PipelineRunner {
    /// Queue a job. Returns `false` (and queues nothing) when the same kind
    /// of job for the same session is already queued or running.
    @discardableResult
    func enqueueProcessing(_ item: QueuedSession) -> Bool {
        guard duplicateJob(of: item) == nil else {
            logger.info("duplicate job ignored session=\(item.session.lastPathComponent, privacy: .public)")
            return false
        }
        nextJobOrder += 1
        jobs.append(ProcessingJob(item: item, order: nextJobOrder))
        logger.info("queued session=\(item.session.lastPathComponent, privacy: .public) jobs=\(self.jobs.count, privacy: .public)")
        requestSchedule()
        return true
    }

    /// Queue a job and wait for its result.
    func runQueued(_ session: URL, config: AppConfig, job: QueuedSession.Job) async -> CLIResult {
        await withCheckedContinuation { cont in
            let item = QueuedSession(session: session, config: config, job: job) { cont.resume(returning: $0) }
            if let existing = duplicateJob(of: item) {
                let error = Self.duplicateMessage(existing: existing.item.job.kind, requested: job.kind)
                cont.resume(returning: CLIResult(ok: false, error: error))
            } else {
                enqueueProcessing(item)
            }
        }
    }

    /// The queued or running job that `item` would repeat, if any.
    func duplicateJob(of item: QueuedSession) -> ProcessingJob? {
        let kind = item.job.duplicateKind
        return jobs.first { other in
            // A summary job that only makes the outline now has its summary
            // saved: a new request for the session waits for it, it does not
            // repeat it.
            guard other.stage != .outline || other.item.job.kind == .outline else { return false }
            return Self.samePath(other.session, item.session) && other.item.job.duplicateKind == kind
        }
    }

    /// Why a request is refused. A re-transcribe is refused while the
    /// recording job of its meeting runs, also after the transcript is done
    /// and while the summary is written: that is not the same request.
    static func duplicateMessage(existing: QueuedSession.Job.Kind, requested: QueuedSession.Job.Kind) -> String {
        existing == requested
            ? "Already queued"
            : "This meeting is still being processed. Try again when it is done."
    }

    // MARK: - Reading the queue

    /// Jobs not started yet, in the order they start.
    var waitingJobs: [ProcessingJob] {
        jobs.filter { !$0.isStarted }.sorted { $0.order < $1.order }
    }

    /// Started jobs, oldest first.
    var runningJobs: [ProcessingJob] {
        jobs.filter(\.isStarted).sorted { $0.order < $1.order }
    }

    /// Number of jobs waiting to start.
    var queuedSessionCount: Int { waitingJobs.count }

    /// True while any job is queued or runs.
    var isProcessingActive: Bool { !jobs.isEmpty }

    /// 1-based position of `session` among the waiting jobs, or `nil` when it
    /// isn't waiting.
    func queuePosition(of session: URL) -> Int? {
        waitingJobs.firstIndex { Self.samePath($0.session, session) }.map { $0 + 1 }
    }

    /// The started job of `session`, if any. At most one runs per session.
    func runningJob(for session: URL) -> ProcessingJob? {
        jobs.first { $0.isStarted && Self.samePath($0.session, session) }
    }

    /// Progress of the only running job; `nil` when none or several run, so
    /// a single status line never shows one job's value for all of them.
    var transcriptionProgress: Double? {
        let running = runningJobs
        guard running.count == 1 else { return nil }
        return running.first?.transcription.progress
    }

    /// "Processing 3 meetings" while several jobs run, else `nil`.
    var processingSummary: String? {
        let count = runningJobs.count
        return count > 1 ? "Processing \(count) meetings" : nil
    }

    // MARK: - Changing the queue

    /// Drop every waiting job for `session`. A running job is not touched;
    /// stop it with `cancelProcessing(_:)`.
    func removeFromQueue(_ session: URL) {
        for job in waitingJobs where Self.samePath(job.session, session) {
            remove(job)
        }
    }

    /// Take a waiting job out of the queue.
    func remove(_ job: ProcessingJob) {
        guard !job.isStarted else { return }
        jobs.removeAll { $0 === job }
        appendSessionLog(job.session, "removed from the processing queue")
        dropPlannedWork(of: job)
        job.item.completion?(CLIResult(ok: false, error: Self.cancelledError))
        requestSchedule()
    }

    /// Move a waiting job to the front of the queue. Older waiting jobs of
    /// its session go with it: a summary must not pass its own transcript.
    func runNext(_ job: ProcessingJob) {
        guard !job.isStarted else { return }
        let moved = waitingJobs.filter { $0.order <= job.order && Self.samePath($0.session, job.session) }
        let first = (jobs.map(\.order).min() ?? 0) - moved.count
        for (offset, one) in moved.enumerated() { one.order = first + offset }
        requestSchedule()
    }

    /// Stop one job and leave the others running. A waiting job is removed.
    func cancel(_ job: ProcessingJob) {
        guard job.isStarted else {
            remove(job)
            return
        }
        job.isCancelling = true
        job.task?.cancel()
        // A job between stages waits for a place; let it see the cancel now.
        job.placeWaiter?.resume()
        job.placeWaiter = nil
    }

    /// Stop the running job of `session`, if any.
    func cancelProcessing(_ session: URL) {
        if let job = runningJob(for: session) { cancel(job) }
    }

    // MARK: - Scheduling

    /// Schedule on the next main-actor turn, once for many requests in a row.
    func requestSchedule() {
        guard !isScheduleRequested else { return }
        isScheduleRequested = true
        Task { @MainActor [weak self] in self?.scheduleJobs() }
    }

    /// Give free places to the oldest jobs that may start.
    func scheduleJobs() {
        isScheduleRequested = false
        let wanting = jobs.filter { $0.phase != .running }.sorted { $0.order < $1.order }
        var occupied: [ProcessingLane: Int] = [:]
        for job in jobs where job.phase == .running {
            occupied[job.lane, default: 0] += 1
        }
        let decision = LaneScheduler.decide(
            candidates: wanting.map { job in
                .init(id: job.id, session: Self.pathKey(job.session), lane: job.lane, ownsSession: job.isStarted)
            },
            occupied: occupied,
            busySessions: Set(runningJobs.map { Self.pathKey($0.session) }),
            recordingActive: state.isRecording,
            limits: concurrencyLimits,
        )
        for job in wanting {
            job.blockReason = decision.blocked[job.id]
            job.showSpeakerWait()
        }
        for id in decision.granted {
            guard let job = jobs.first(where: { $0.id == id }) else { continue }
            let isFirstStage = !job.isStarted
            job.grantPlace()
            if isFirstStage { start(job) }
        }
        refreshProcessingState()
    }

    /// Release the place of the current stage and wait for a place in the
    /// lane of `stage`. Returns at once when the job is cancelled.
    func advance(_ job: ProcessingJob, to stage: ProcessingJob.Stage) async {
        job.stage = stage
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { cont in
            job.placeWaiter = cont
            job.phase = .betweenStages
            requestSchedule()
        }
    }

    private func start(_ job: ProcessingJob) {
        let work = Task { await run(job) }
        job.task = work
        Task { [weak self] in
            let result = await work.value
            self?.jobEnded(job, result: result)
        }
    }

    private func jobEnded(_ job: ProcessingJob, result: CLIResult) {
        jobs.removeAll { $0 === job }
        job.task = nil
        if runningJobs.isEmpty, processingState == .transcribing || processingState == .summarizing {
            setProcessingState(.idle)
        }
        job.item.completion?(result)
        requestSchedule()
    }

    private func run(_ job: ProcessingJob) async -> CLIResult {
        switch job.item.job {
        case .recording(let summarize):
            await processRecording(job, summarize: summarize)
            return CLIResult(ok: true, error: "")
        case let .transcribe(languageOverride, backendOverride):
            return await runTranscribeJob(job, languageOverride: languageOverride, backendOverride: backendOverride)
        case let .summarize(profile, overrides):
            return await runSummarizeJob(job, profile: profile, overrides: overrides)
        case .outline:
            return await runOutlineJob(job)
        case .fixSpeakers:
            return await runFixSpeakersJob(job)
        case .separateSpeakers(let summarize):
            return await runSeparateSpeakersJob(job, summarize: summarize)
        }
    }

    // MARK: - Pipeline phase

    /// Record the queue's phase and show it unless a recording, or a
    /// question about the recording that just ended, owns the UI.
    func setProcessingState(_ newState: AppState) {
        processingState = newState
        guard !state.isRecording, !isAwaitingRecordingAnswer else { return }
        state = newState
    }

    /// Show the stage of the oldest running job. Several jobs show one line
    /// through `processingSummary`.
    func refreshProcessingState() {
        guard let oldest = runningJobs.first else { return }
        setProcessingState(oldest.appState)
    }

    /// Show the end of `job` (done, error) unless other jobs still run: then
    /// their phase stays on screen and the notification tells the outcome.
    func publishOutcome(_ outcome: AppState, of job: ProcessingJob) {
        guard !runningJobs.contains(where: { $0 !== job }) else { return }
        setProcessingState(outcome)
    }

    // MARK: - Paths

    /// Session folders compare by standardized path: a trailing slash or a
    /// `file://` form must not make one session look like two.
    static func pathKey(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        pathKey(lhs) == pathKey(rhs)
    }
}
