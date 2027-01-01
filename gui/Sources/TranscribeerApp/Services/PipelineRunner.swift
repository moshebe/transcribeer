import AVFoundation
import CaptureCore
import Foundation
import os.log
import TranscribeerCore
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "pipeline")

/// Appends timestamped lines to a session's `run.log` file.
struct SessionLogger {
    let logPath: URL

    func log(_ message: String) {
        let timestamp = DateFormatter.localizedString(
            from: Date(),
            dateStyle: .none,
            timeStyle: .medium
        )
        let data = Data("[\(timestamp)] \(message)\n".utf8)

        if let handle = try? FileHandle(forWritingTo: logPath) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logPath)
        }
    }
}

/// Runs the transcribeer pipeline using native Swift services.
@Observable
@MainActor
final class PipelineRunner {
    var state: AppState = .idle {
        didSet {
            if !state.isRecording { displaySleepBlocker.release() }
            // Work on this Mac waits for the recording; start it when it ends.
            if oldValue.isRecording != state.isRecording {
                requestSchedule()
                tellDiarizationGate(recording: state.isRecording)
            }
        }
    }
    var currentSession: URL?

    /// Grows with each recording start and end, so the gate ignores a late call.
    private static var diarizationGateRevision = 0

    /// Told when a recording starts and ends. Only tests change it.
    var diarizationGate = DiarizationGate.shared

    /// Speaker separation is work on this Mac too: none starts while a
    /// recording runs, also at the end of a cloud job.
    private func tellDiarizationGate(recording: Bool) {
        Self.diarizationGateRevision += 1
        let revision = Self.diarizationGateRevision
        let gate = diarizationGate
        Task { await gate.setRecording(recording, revision: revision) }
    }
    /// Sessions from Record until the hand-off to the queue (capture, mix,
    /// post-recording prompt). History must not delete them.
    var recordingLaneSessions: Set<URL> = []
    var promptProfile: String?

    /// Context captured when meeting detection auto-starts a recording.
    /// Populated before `startRecording(config:)` is called by the app layer;
    /// surfaced in the session run log so auto-started sessions can be
    /// distinguished from manual ones later.
    struct MeetingAutoStartContext: Equatable {
        var appName: String
        /// Bundle ID of the detected meeting app; picks the title reader.
        var appBundleID: String?
        var title: String?
        var delaySeconds: Int
    }

    /// Non-nil when the current recording was auto-started by meeting detection.
    var meetingAutoStartContext: MeetingAutoStartContext?

    /// True when the current recording was auto-started by meeting detection.
    var meetingAutoStarted: Bool { meetingAutoStartContext != nil }

    let transcriptionService = TranscriptionService()

    /// Warns while recording when the mic or system audio goes silent.
    let silentAudioWatcher = SilentAudioWatcher()

    /// Warns, then stops the recording, when the sessions volume runs low.
    let lowDiskGuard = LowDiskGuard()

    /// Stops the recording when the capture files cannot be written.
    let writeFailureGuard = WriteFailureGuard()

    /// Notes the user writes on the recording page. Saved while typing, when
    /// the capture stops and when the app quits.
    let recordingNotes = RecordingNotes()
    /// Capture monitors of the running recording, for the live level meter.
    private(set) var liveCapture: LiveCapture?
    /// When the user asked to stop the running recording. The files close and
    /// the mix runs after it, so the page shows that it saves.
    private(set) var recordingStopRequestedAt: Date?
    /// The recording the user chose to discard: it goes to the Trash when the
    /// capture has stopped, with no processing.
    @ObservationIgnored var discardRequestedSession: URL?
    /// Saves of open summary edits, by session path (`saveOpenSummaryEdit`).
    @ObservationIgnored var summaryEditSavers: [String: @MainActor () -> Void] = [:]

    /// Observable source of meeting participants scraped from Zoom's UI.
    /// Kept as a property so the UI layer can read `.snapshot` for live state.
    /// Started/stopped in lock-step with recording to avoid background AX
    /// traffic when idle.
    let participantsWatcher = ZoomParticipantsWatcher()

    /// Latest Zoom meeting topic observed while recording. `nil` when not
    /// recording, the enricher is disabled, or Zoom has no detectable topic.
    /// Read in the background until Zoom exposes a title for this recording.
    private(set) var liveMeetingTitle: String?

    // MARK: - Track 4.3: Post-recording prompt

    /// Non-nil while waiting for the user to pick a post-recording action.
    /// The sheet observes this alongside `state == .awaitingPostRecordingChoice`.
    private(set) var postRecordingSessionName: String?
    /// Duration of the captured audio, set alongside `awaitingPostRecordingChoice`.
    private(set) var postRecordingDuration: TimeInterval = 0
    @ObservationIgnored private var postRecordingContinuation: CheckedContinuation<PostRecordingChoice, Never>?

    // MARK: - Track 4.5: Long-recording confirmation

    /// Non-nil while waiting for the user to confirm summarization of a long recording.
    private(set) var pendingLongRecordingDuration: TimeInterval?
    @ObservationIgnored private var longRecordingContinuation: CheckedContinuation<Bool, Never>?

    /// True while the recording that just ended waits for the user to answer
    /// the post-recording prompt or the long-recording check.
    var isAwaitingRecordingAnswer: Bool {
        postRecordingSessionName != nil || pendingLongRecordingDuration != nil
    }

    private var recordingTask: Task<Void, Never>?
    /// Fired when `runRecording` has handled the capture result, so a quit
    /// can wait for it (see `stopForTermination`).
    @ObservationIgnored private(set) var recordingHandled: OneShotSignal?

    // MARK: - Processing queue

    /// Queued and running jobs. See `PipelineRunnerQueue.swift`.
    var jobs: [ProcessingJob] = []
    /// How many jobs run at once in each lane. Set from config by the app.
    var concurrencyLimits = ConcurrencyLimits() {
        didSet { requestSchedule() }
    }
    /// Sessions whose speakers were fixed after their summary was made:
    /// the detail offers "Summarize Again…". See `PipelineRunner+Speakers.swift`.
    var summaryOutdatedSessions: [String: SummaryOutdatedReason] = [:]
    /// Local speaker separation for "Fix Speakers" and the separation after
    /// a transcription. Only tests change it.
    @ObservationIgnored var speakerDiarize: DualSourceTranscriber.Diarizer = { url, count in
        try await DiarizationService.diarize(audioURL: url, numSpeakers: count)
    }
    /// Changes when a transcript is saved before its speakers are separated.
    /// See `PipelineRunner+Separation.swift`.
    var savedTranscript = SavedTranscript()
    @ObservationIgnored var nextJobOrder = 0
    @ObservationIgnored var isScheduleRequested = false
    /// Phase of the processing queue. Mirrored into `state` whenever no
    /// recording is in progress, and restored when one ends.
    var processingState: AppState = .idle

    /// Active participants recorder for the current session, `nil` when idle.
    private var participantsRecorder: SessionParticipantsRecorder?
    private var titlePollTask: Task<Void, Never>?
    /// Start-time calendar match. Cancelled and awaited before the stop match.
    @ObservationIgnored var calendarStartTask: Task<Void, Never>?
    @ObservationIgnored private let displaySleepBlocker = DisplaySleepBlocker()

    /// Append a timestamped line to the current session's `run.log`. No-op
    /// when no session is active. Used by the app layer to record events that
    /// happen outside `runPipeline`, e.g. meeting-driven auto-stop.
    func appendRunLog(_ message: String) {
        guard let session = currentSession else { return }
        SessionLogger(logPath: session.appendingPathComponent("run.log")).log(message)
    }

    /// Starts a recording even while earlier ones are still processing:
    /// audio that isn't captured is lost for good, processing can wait.
    func startRecording(config: AppConfig) {
        guard !state.isRecording else { return }
        answerPendingQuestionsForNewRecording()

        let session = SessionManager.newSession(sessionsDir: config.expandedSessionsDir)
        currentSession = session
        recordingLaneSessions.insert(session)
        promptProfile = nil
        recordingStopRequestedAt = nil
        discardRequestedSession = nil
        recordingNotes.begin(session: session)
        let startTime = Date()
        // Persist start time immediately so it’s visible in the sidebar
        // while the recording is still in progress.
        SessionManager.setRecordingTimes(session, startedAt: startTime, endedAt: nil)
        startParticipantsCapture(for: session, config: config)
        startTitlePolling(config: config)
        startCalendarMatch(for: session, startedAt: startTime, config: config)
        state = .recording(startTime: startTime)
        if config.keepScreenAwakeWhileRecording {
            displaySleepBlocker.acquire()
        }

        let handled = OneShotSignal()
        recordingHandled = handled
        recordingTask = Task {
            await runRecording(session: session, startedAt: startTime, config: config)
            handled.fire()
        }
    }

    func stopRecording() {
        guard state.isRecording else { return }
        if recordingStopRequestedAt == nil { recordingStopRequestedAt = Date() }
        recordingNotes.flush()
        CaptureService.stop()
    }

    /// Cancel the running job when it is the only one, or answer a pending
    /// question about the recording that just ended. Does nothing while
    /// recording (use `stopRecording` for that). With several jobs, stop one
    /// with `cancel(_:)` or `cancelProcessing(_:)`.
    ///
    /// Cancellation is cooperative: WhisperKit and the network calls check
    /// `Task.isCancelled` at checkpoints. The CoreML compile step has no
    /// hook, so the job's `isCancelling` flag shows the stop is pending.
    func cancelProcessing() {
        switch state {
        case .transcribing, .summarizing:
            let running = runningJobs
            if running.count == 1, let job = running.first { cancel(job) }
        case .awaitingPostRecordingChoice:
            resolvePostRecordingChoice(.saveOnly)
        case .awaitingLongRecordingConfirmation:
            confirmLongRecording(false)
        default:
            break
        }
    }

    /// Capture audio until the user (or meeting end) stops, then hand the
    /// session to the processing queue.
    private func runRecording(session: URL, startedAt: Date, config: AppConfig) async {
        defer { recordingLaneSessions.remove(session) }
        let audioPath = session.appendingPathComponent("audio.m4a")
        let logger = SessionLogger(logPath: session.appendingPathComponent("run.log"))

        logger.log("session=\(session.path)")
        logger.log("pipeline=\(config.pipelineMode) lang=\(config.language) diarize=\(config.diarization)")
        for line in CaptureService.describeDevices(audio: config.audio) {
            logger.log(line)
        }
        if let ctx = meetingAutoStartContext {
            let titlePart = ctx.title.map { "title=\"\($0)\"" } ?? "title=<none>"
            logger.log(
                "start=auto meeting.app=\(ctx.appName) \(titlePart) delay=\(ctx.delaySeconds)s"
            )
        } else {
            logger.log("start=manual")
        }

        // Record — in-process via CaptureCore (uses app's TCC permission)
        logger.log("capture started")
        let micActivity = SignalActivityMonitor()
        let sysActivity = SignalActivityMonitor()
        silentAudioWatcher.log = logger.log
        silentAudioWatcher.start(mic: micActivity, system: sysActivity)
        lowDiskGuard.log = logger.log
        lowDiskGuard.onStop = { [weak self] in self?.stopRecording() }
        lowDiskGuard.start { DiskSpacePolicy.freeBytes(at: session) }
        let writeHealth = WriteHealthMonitor()
        writeFailureGuard.log = logger.log
        writeFailureGuard.onStop = { [weak self] in self?.stopRecording() }
        writeFailureGuard.start(writeHealth)
        liveCapture = LiveCapture(mic: micActivity, system: sysActivity, writeHealth: writeHealth)
        let recordResult = await CaptureService.record(
            to: session,
            duration: nil,
            audio: config.audio,
            micActivity: micActivity,
            sysActivity: sysActivity,
            writeHealth: writeHealth
        )
        liveCapture = nil
        silentAudioWatcher.stop()
        lowDiskGuard.stop()
        writeFailureGuard.stop()
        stopParticipantsCapture()
        recordingNotes.end()
        releaseRecordingState()
        if discardIfRequested(session, logger: logger) { return }

        switch recordResult {
        case .permissionDenied(let detail):
            reportCaptureFailure("capture failed: \(detail)", userFacing: detail, logger: logger)
        case .error(let err):
            reportCaptureFailure("capture failed: \(err)", userFacing: err, logger: logger)
        case .noAudio:
            logger.log("no audio captured")
        case .interrupted:
            // The app is quitting. Don't queue processing: launch recovery
            // mixes the capture files, and the user decides on a transcript.
            SessionManager.setRecordingTimes(session, startedAt: startedAt, endedAt: Date())
            logger.log("capture stopped for quit; mix left for launch recovery")
        case .recorded:
            let size = (try? FileManager.default.attributesOfItem(
                atPath: audioPath.path
            )[.size] as? UInt64) ?? 0
            logger.log("recorded \(size) bytes")
            // Stamp the wall-clock end of the capture so the sidebar can
            // show a "10:30 – 11:15" range for calendar correlation.
            await stampRecordingEnd(session, startedAt: startedAt, config: config, log: logger.log)
            await handOffRecording(session, config: config, logger: logger)
        }
    }

    /// Decide what to do with a finished recording while still in the
    /// recording lane — the post-recording prompt and the long-recording check
    /// are asked now, not when the job reaches the front of the queue, so an
    /// unanswered question never stalls the queue. Then queue the work.
    private func handOffRecording(_ session: URL, config: AppConfig, logger: SessionLogger) async {
        let plan = await recordingPlan(for: session, config: config, logger: logger)
        // Clear a post-recording question, unless the next recording has
        // already taken the UI.
        if !state.isRecording {
            state = isProcessingActive ? processingState : .idle
        }
        switch plan {
        case .discard:
            // Move to the Trash, not delete: the user can still get it back.
            if !SessionManager.deleteSession(session) {
                logger.log("discard: could not move the session to the Trash")
            }
        case .saveOnly:
            // Don't replace the queue's phase with "done" for this one.
            await finishSession(session, config: config, outcome: .recordingSaved, showDone: !isProcessingActive)
        case .transcribe(let summarize):
            if isProcessingActive {
                logger.log("queued with \(jobs.count) job(s) still processing")
            }
            enqueueProcessing(QueuedSession(
                session: session,
                config: config,
                job: .recording(summarize: summarize),
                promptProfile: promptProfile,
            ))
        }
    }

    private enum RecordingPlan: Equatable {
        case discard, saveOnly
        case transcribe(summarize: Bool)
    }

    private func recordingPlan(for session: URL, config: AppConfig, logger: SessionLogger) async -> RecordingPlan {
        guard config.pipelineMode != "record-only" else { return .saveOnly }
        let duration = await Self.audioDuration(session)
        var summarize = config.pipelineMode != "record+transcribe"

        // Track 4.3 — prompt-on-stop. Not asked once the next recording has
        // started: it owns the UI.
        if config.promptOnStop, !state.isRecording {
            switch await askPostRecordingChoice(session: session, duration: duration) {
            case .discard:
                logger.log("post-recording: discard")
                return .discard
            case .saveOnly:
                logger.log("post-recording: save-only")
                return .saveOnly
            case .transcribeOnly:
                logger.log("post-recording: transcribe-only")
                summarize = false
            case .transcribeAndSummarize:
                logger.log("post-recording: transcribe-and-summarize")
            }
        }

        // Track 4.5 — long-recording confirmation. Skipped without asking once
        // the next recording has started; it can be summarized from History.
        let threshold = Double(config.longRecordingThresholdMinutes) * 60
        if summarize, threshold > 0, duration > threshold {
            summarize = state.isRecording ? false : await askLongRecordingConfirmation(duration: duration)
            logger.log("long-recording: summarization \(summarize ? "confirmed" : "skipped")")
        }
        return .transcribe(summarize: summarize)
    }

    private static func audioDuration(_ session: URL) async -> TimeInterval {
        let audioURL = session.appendingPathComponent("audio.m4a")
        return (try? await AVURLAsset(url: audioURL).load(.duration))?.seconds ?? 0
    }

    /// Transcribe, and summarize when `summarize`, one finished recording.
    /// Goes through the queue like a recording, and returns when it is done.
    func processSession(_ session: URL, config: AppConfig, summarize: Bool) async {
        _ = await runQueued(session, config: config, job: .recording(summarize: summarize))
    }

    /// Body of a queued recording job: transcribe, then summarize in the
    /// summary lane. The transcription place is free while it waits.
    func processRecording(_ job: ProcessingJob, summarize: Bool) async {
        let session = job.session
        let config = job.item.config
        let logger = SessionLogger(logPath: session.appendingPathComponent("run.log"))

        guard await performTranscription(job, summarize: summarize, logger: logger) else { return }

        // The transcript is saved; a stop here keeps it and skips the summary.
        if let pending = job.pendingSeparation, !pending.separated, await !separateSpeakers(job, pending: pending) {
            await finishSession(session, config: config, outcome: .transcriptReady, job: job)
            return
        }

        guard summarize else {
            await finishSession(session, config: config, outcome: .transcriptReady, job: job)
            return
        }

        await advance(job, to: .summary)
        // Summarize (LLM) — failure here is non-fatal
        let outcome = await performSummarization(job, logger: logger)
        // The planned summary is saved, failed or stopped: nothing is left for
        // the next start. `commitSummary` and `streamSummary` removed it already.
        PendingSpeakerSeparation.remove(from: session)
        await finishSession(session, config: config, outcome: outcome, job: job)
    }

    // MARK: - Track 4.3 post-recording prompt

    /// Suspends the recording lane until the user picks an action.
    private func askPostRecordingChoice(session: URL, duration: TimeInterval) async -> PostRecordingChoice {
        let choice = await withCheckedContinuation { (cont: CheckedContinuation<PostRecordingChoice, Never>) in
            postRecordingContinuation = cont
            postRecordingSessionName = SessionManager.displayName(session)
            postRecordingDuration = duration
            state = .awaitingPostRecordingChoice
        }
        postRecordingSessionName = nil
        postRecordingDuration = 0
        return choice
    }

    /// Suspends the recording lane until the user confirms (or skips)
    /// summarizing a long recording.
    private func askLongRecordingConfirmation(duration: TimeInterval) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            longRecordingContinuation = cont
            pendingLongRecordingDuration = duration
            state = .awaitingLongRecordingConfirmation
        }
    }

    /// A new recording takes the UI, so answer any question still pending for
    /// the previous one: process it as if there were no prompt, but skip the
    /// summary of a long recording (it can be summarized from History).
    private func answerPendingQuestionsForNewRecording() {
        if postRecordingContinuation != nil {
            appendRunLog("post-recording: unanswered when the next recording started")
            resolvePostRecordingChoice(.transcribeAndSummarize)
        }
        if longRecordingContinuation != nil {
            appendRunLog("long-recording: unanswered when the next recording started")
            confirmLongRecording(false)
        }
    }

    // MARK: - Track 4.3 resolution

    /// Called from the PostRecordingSheet to resolve the awaited continuation.
    func resolvePostRecordingChoice(_ choice: PostRecordingChoice) {
        postRecordingContinuation?.resume(returning: choice)
        postRecordingContinuation = nil
    }

    // MARK: - Track 4.5 resolution

    /// Called from the LongRecordingConfirmationSheet to resolve the awaited continuation.
    func confirmLongRecording(_ shouldSummarize: Bool) {
        pendingLongRecordingDuration = nil
        longRecordingContinuation?.resume(returning: shouldSummarize)
        longRecordingContinuation = nil
    }

    // MARK: - Failure reporting

    /// Log a processing failure, flip the queue's state to `.error`, and post
    /// a user notification.
    private func reportFailure(_ logMessage: String, userFacing: String, logger: SessionLogger, job: ProcessingJob) {
        logger.log(logMessage)
        publishOutcome(.error(userFacing), of: job)
        NotificationManager.notifyError(userFacing)
    }

    /// Called when capture ends. `state` still holds the recording that just
    /// ended, and a new one can't start until it is cleared, so everything
    /// that checks `state.isRecording` (Stop, on-device processing, the
    /// post-recording prompts) would otherwise see a recording forever.
    func releaseRecordingState() {
        guard state.isRecording else { return }
        state = isProcessingActive ? processingState : .idle
    }

    /// A capture failure ends the recording, so it owns `state` directly.
    private func reportCaptureFailure(_ logMessage: String, userFacing: String, logger: SessionLogger) {
        logger.log(logMessage)
        state = .error(userFacing)
        NotificationManager.notifyError(userFacing)
    }

    private func performTranscription(_ job: ProcessingJob, summarize: Bool, logger: SessionLogger) async -> Bool {
        let session = job.session
        let config = job.item.config
        job.isTranscribing = true
        defer { job.isTranscribing = false }
        logger.log("transcription started")

        let startedAt = Date()
        do {
            try await checkTranscriptionLimit(config: config, session: session)
            let result = try await transcriptionService.transcribe(
                session: session,
                config: config,
                run: job.transcription,
            )
            job.pendingSeparation = try commitTranscript(
                result.text,
                segments: result.segments,
                session: session,
                config: config,
                startedAt: startedAt,
                detectedLanguage: job.transcription.detectedLanguage,
                summarize: summarize,
                promptProfile: job.item.promptProfile,
            )
            logger.log("transcription done")
            return true
        } catch is CancellationError {
            logger.log("transcription cancelled")
            return false
        } catch {
            if Task.isCancelled {
                logger.log("transcription cancelled")
                return false
            }
            SessionManager.recordFailure(
                session,
                SessionFailure(stage: .transcription, message: error.localizedDescription),
            )
            let message = "Transcription failed: \(error.localizedDescription)"
            reportFailure(message, userFacing: message, logger: logger, job: job)
            return false
        }
    }

    /// Summarize the transcript. Never throws: the transcript is what
    /// matters. Returns `.summaryFailed` only for a real failure; a
    /// cancelled summary is `.transcriptReady`.
    func performSummarization(_ job: ProcessingJob, logger: SessionLogger) async -> CompletionOutcome {
        let session = job.session
        let config = job.item.config
        let profile = job.item.promptProfile
        let transcriptPath = session.appendingPathComponent("transcript.txt")
        logger.log("summarization started backend=\(config.llmBackend) model=\(config.llmModel) profile=\(profile ?? "default")")
        do {
            let transcript = try String(contentsOf: transcriptPath, encoding: .utf8)
            let customPrompt = SummarizationService.loadPromptProfile(profile)
            _ = try await streamSummary(
                session: session,
                transcript: transcript,
                config: config,
                prompt: customPrompt,
                job: job,
            )
            logger.log("summarization done")
            return .summaryReady
        } catch is CancellationError {
            logger.log("summarization cancelled")
            return .transcriptReady
        } catch {
            // A cancelled network request ends with `URLError.cancelled`, not
            // with `CancellationError`. That is a cancel, not a failure.
            if Task.isCancelled {
                logger.log("summarization cancelled")
                return .transcriptReady
            }
            // Non-fatal — the transcript is what matters — but recorded on the
            // session so the user sees it in History.
            logger.log("summarization failed: \(error.localizedDescription)")
            SessionManager.recordFailure(
                session,
                SessionFailure(stage: .summarization, message: error.localizedDescription),
            )
            return .summaryFailed
        }
    }
}

// MARK: - Finish

extension PipelineRunner {
    func finishSession(
        _ session: URL,
        config: AppConfig,
        outcome: CompletionOutcome,
        showDone: Bool = true,
        job: ProcessingJob? = nil,
    ) async {
        // Compact the raw capture sidecars before announcing `.done`, so a
        // re-transcribe triggered off the finished session never resolves a
        // raw `.caf` that compaction is about to delete.
        await compactSourceSidecars(in: session, ffmpegPath: config.audio.ffmpegPath)
        if showDone {
            let done = AppState.done(sessionPath: session.path, outcome: outcome)
            if let job { publishOutcome(done, of: job) } else { setProcessingState(done) }
        }
        let description = try? String(
            contentsOf: session.appendingPathComponent(SessionFiles.descriptionFile),
            encoding: .utf8
        )
        NotificationManager.notifyDone(
            outcome: outcome,
            sessionName: SessionManager.displayName(session),
            description: description,
            sessionPath: session.path
        )
        Task {
            await IntegrationDispatcher.dispatch(session: session, config: config)
        }
    }
}

// MARK: - Meeting context

extension PipelineRunner {
    /// Spin up participant observation for the given session. Started at the
    /// top of `startRecording` so even the early moments of a meeting are
    /// captured. Torn down from every path that ends the recording.
    ///
    /// No-op when the Zoom enricher is disabled in `config` or when the
    /// participant cap is set to 0 — avoids background AX polling for users
    /// who have opted out.
    private func startParticipantsCapture(for session: URL, config: AppConfig) {
        guard config.zoomEnricherEnabled, config.maxMeetingParticipants > 0 else {
            logger.info("zoom enricher disabled (enabled=\(config.zoomEnricherEnabled) cap=\(config.maxMeetingParticipants)) — skipping participant capture")
            return
        }
        participantsWatcher.start()
        let recorder = SessionParticipantsRecorder(
            session: session,
            watcher: participantsWatcher,
            maxParticipants: config.maxMeetingParticipants,
        )
        participantsRecorder = recorder
        recorder.start()
    }

    private func stopParticipantsCapture() {
        participantsRecorder?.stop()
        participantsRecorder = nil
        participantsWatcher.stop()
        stopTitlePolling()
    }

    /// Poll the Zoom AX topic every 2 s until a title is found. No-op when the Zoom enricher
    /// is disabled — same contract as `startParticipantsCapture`.
    /// A Slack huddle reads its title once; `SlackHuddleTitleReader` always returns one.
    ///
    /// Once a non-nil title is observed it is sticky for the rest of the
    /// session: later polls that return nil (e.g. the meeting window closed
    /// before recording stops) do not wipe the UI label.
    private func startTitlePolling(config: AppConfig) {
        titlePollTask?.cancel()
        if let title = meetingAutoStartContext?.title {
            applyMeetingTitle(title)
            return
        }
        if meetingAutoStartContext?.appBundleID == MeetingDetector.slackBundleID {
            titlePollTask = Task { @MainActor [weak self] in
                let title = await SlackHuddleTitleReader.meetingTitle()
                guard !Task.isCancelled else { return }
                self?.applyMeetingTitle(title)
            }
            return
        }
        guard config.zoomEnricherEnabled else { return }
        titlePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let title = await ZoomTitleReader.meetingTitle()
                guard !Task.isCancelled else { return }
                if let title {
                    self?.applyMeetingTitle(title)
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func applyMeetingTitle(_ title: String) {
        liveMeetingTitle = title
        guard meetingAutoStarted, let session = currentSession else { return }
        let source: SessionNameSource = meetingAutoStartContext?.appBundleID == MeetingDetector.slackBundleID
            ? .slack
            : .zoom
        SessionManager.setAutomaticName(session, title, source: source)
    }

    private func stopTitlePolling() {
        titlePollTask?.cancel()
        titlePollTask = nil
        liveMeetingTitle = nil
    }
}

// MARK: - Source sidecar compaction

private extension PipelineRunner {
    /// Compress the raw per-source capture sidecars to `.m4a` and drop the
    /// originals once transcription no longer needs them. Runs as post-pipeline
    /// cleanup; failures are logged and never block the session.
    func compactSourceSidecars(in session: URL, ffmpegPath: String) async {
        let logger = SessionLogger(logPath: session.appendingPathComponent("run.log"))
        let compression = await SourceSidecarCompressor.compressSession(
            in: session,
            ffmpegPath: ffmpegPath
        )
        logSidecarCompression(compression, logger: logger)

        let cleanup = SessionManager.removeCaptureAudioSidecars(in: session)
        if cleanup.bytesFreed > 0 {
            logger.log("removed raw capture sidecars \(cleanup.bytesFreed) bytes")
        }
    }

    func logSidecarCompression(
        _ report: SourceSidecarCompressor.Report,
        logger: SessionLogger
    ) {
        if report.compressedCount > 0 {
            let methods = report.methods.joined(separator: ",")
            logger.log("compressed source sidecars count=\(report.compressedCount) methods=\(methods)")
        }
        for failure in report.failed {
            logger.log("source sidecar compression failed: \(failure)")
        }
    }
}
