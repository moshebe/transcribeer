import Foundation
import TranscribeerCore
import TranscribeerSessions

/// A run that finished without a usable result. The previous result stays.
enum PipelineResultError: LocalizedError {
    case emptyTranscript
    case emptySummary

    var errorDescription: String? {
        switch self {
        case .emptyTranscript: "The transcription returned no text."
        case .emptySummary: "The model returned an empty summary."
        }
    }
}

/// Committing run results. A run keeps its output in memory and commits the
/// files and `meta.json` values in one step at the end, through
/// `SessionManager.commitResult`. A failed, cancelled or empty run commits
/// nothing, so the previous result stays on disk.
extension PipelineRunner {
    /// Commit a finished transcription: `transcript.txt`, `segments.json`
    /// (when given), the language fields and `transcription_meta`. An older
    /// `segments.json` never stays next to a transcript it does not belong to.
    ///
    /// Checks for cancellation first: the transcriber can return a result
    /// after the user pressed Stop, and that result must not replace anything.
    /// `detectedLanguage` comes from the job's own run, never from another job.
    ///
    /// The planned work is saved with it (`PendingSpeakerSeparation`) and
    /// returned: when the microphone voices are to be separated
    /// (`diarize_mic_multiuser`), the transcript has one label for them and
    /// the separation is left; when `summarize`, the summary is left.
    @discardableResult
    func commitTranscript(
        _ text: String,
        segments: SessionSegments? = nil,
        session: URL,
        config: AppConfig,
        startedAt: Date,
        detectedLanguage: String? = nil,
        summarize: Bool = false,
        promptProfile: String? = nil,
    ) throws -> PendingSpeakerSeparation? {
        try Task.checkCancellation()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineResultError.emptyTranscript
        }
        let usage = SessionUsageRecorder.transcriptionUsage(
            session: session,
            config: config,
            duration: Date().timeIntervalSince(startedAt),
        )
        var meta: [String: Any?] = ["transcription_meta": usage.dict()]
        meta.updateValue(config.language.isEmpty ? nil : config.language, forKey: "language")
        if let detected = detectedLanguage {
            meta["detected_language"] = detected
        } else if config.language != "auto" {
            // Explicit language: clear an older auto-detection so the chip
            // doesn't show a stale value.
            meta.updateValue(nil, forKey: "detected_language")
        }
        var files = [SessionFiles.transcriptFile: text]
        if let segments {
            files[SessionSegments.fileName] = try segments.encoded()
        }
        let names = SessionManager.speakerNames(session, forNewTranscript: text)
        meta.updateValue(names.metaValue, forKey: SpeakerNames.metaKey)
        let isNewMeeting = SessionManager.readMeta(session)["transcription_meta"] == nil
        var pending = Self.separationToFollow(
            text: text, segments: segments, session: session, config: config, names: names,
        )
        if summarize {
            // Without a separation only the summary is left.
            pending = pending ?? PendingSpeakerSeparation(
                transcriptSHA256: PendingSpeakerSeparation.digest(text),
                summarize: true,
                namesSaved: names.byLabel,
                separated: true,
            )
            pending?.summarize = true
            pending?.promptProfile = promptProfile
        }
        var sideFiles: [String: String] = [:]
        if let pending {
            sideFiles[PendingSpeakerSeparation.fileName] = try pending.encoded()
        }
        // An old file must not separate or summarize this transcript at the next start.
        try SessionManager.commitResult(
            .transcription,
            in: session,
            files: files,
            meta: meta,
            sideFiles: sideFiles,
            removedSideFiles: [PendingSpeakerSeparation.fileName],
        )
        recordUsage(usage, stage: .transcription, isNewMeeting: isNewMeeting, config: config)
        for line in SubtitleExporter.export(
            transcript: names.apply(to: text),
            to: session,
            formatNames: config.integrations.exportFormats,
        ) {
            appendSessionLog(session, line)
        }
        return pending
    }

    /// Stream summary deltas from the LLM, mirroring them into the job's
    /// `liveSummary` for the detail view. When the stream ends with text,
    /// commit `summary.md` and `summarization_meta` at once, so a Stop, a quit
    /// or a crash in the next step never loses the summary. Then make the
    /// outline and the sidebar description (`finishSummaryExtras`); a cancel
    /// or a failure there keeps the summary and the run counts as done.
    /// Throws `PipelineResultError.emptySummary` for an empty reply.
    func streamSummary(
        session: URL,
        transcript: String,
        config: AppConfig,
        prompt: String?,
        job: ProcessingJob,
        extras complete: SessionOutlineWriter.Complete? = nil,
    ) async throws -> String {
        let (summary, usage): (String, PipelineUsage)
        do {
            (summary, usage) = try await writeSummary(
                session: session, transcript: transcript, config: config, prompt: prompt, job: job,
            )
        } catch {
            // Failed, skipped or stopped: the planned summary is settled. A
            // quit or a crash never gets here, so the next start writes it.
            PendingSpeakerSeparation.settleSummary(in: session)
            throw error
        }
        await finishSummaryExtras(
            summary: summary,
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: job,
            complete: complete,
        )
        return summary
    }

    /// The first step of `streamSummary`: stream, then commit `summary.md`.
    private func writeSummary(
        session: URL,
        transcript: String,
        config: AppConfig,
        prompt: String?,
        job: ProcessingJob,
    ) async throws -> (String, PipelineUsage) {
        try Task.checkCancellation()
        try await checkUsageLimit(.summary, backend: config.llmBackend, config: config, session: session)
        // Text typed in the editor is saved first: it becomes the previous
        // version, and no save of it can land on the new summary.
        saveOpenSummaryEdit(session)
        job.isSummarizing = true
        job.liveSummary = ""
        // Clear on any exit path — success, throw, or cancellation.
        defer {
            job.isSummarizing = false
            job.liveSummary = ""
        }

        let startedAt = Date()
        let userMessage = SummaryContext.userMessage(
            // The summary gets the names the user gave the speakers.
            transcript: SessionManager.speakerNames(session).apply(to: transcript),
            meeting: SummaryContext.meeting(in: session),
        )
        let (accumulated, tokenUsage) = try await SummaryRetry.run(
            backend: LLMBackend.from(config.llmBackend),
            onRetry: { event in
                appendSessionLog(
                    session,
                    "summary retry \(event.failedAttempt)/\(event.maxAttempts) in "
                        + "\(Int(event.delay.rounded()))s: \(event.reason)",
                )
            },
        ) { textArrived in
            let stream = try await SummarizationService.streamSummarize(
                transcript: userMessage,
                backend: config.llmBackend,
                model: config.llmModel,
                ollamaHost: config.ollamaHost,
                prompt: prompt
            )
            var text = ""
            var usage: TokenUsage?
            for try await event in stream {
                try Task.checkCancellation()
                switch event {
                case let .textDelta(fragment):
                    textArrived()
                    text += fragment
                    job.liveSummary = text
                case let .completed(reported):
                    usage = reported
                }
            }
            return (text, usage)
        }
        try Task.checkCancellation()
        guard !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineResultError.emptySummary
        }
        let usage = SessionUsageRecorder.summarizationUsage(
            config: config,
            usage: tokenUsage,
            duration: Date().timeIntervalSince(startedAt),
        )
        try commitSummary(accumulated, usage: usage, session: session)
        recordUsage(usage, stage: .summary, isNewMeeting: false, config: config)
        // The summary is saved: the page shows it as done from here on (`defer`).
        return (accumulated, usage)
    }

    /// The second step after a saved summary: the outline (when the setting
    /// is on) and the sidebar description. The outline reply holds the
    /// description; without an outline the description call runs alone.
    /// Never throws: a cancel or a failure here keeps the summary.
    /// `SessionManager.saveOutline` writes nothing when the summary or the
    /// transcript changed meanwhile.
    func finishSummaryExtras(
        summary: String,
        summaryCompletedAt: Date,
        session: URL,
        config: AppConfig,
        job: ProcessingJob,
        complete: SessionOutlineWriter.Complete? = nil,
    ) async {
        // The user's outline stays: no call for an outline that would not be saved.
        let makesOutline = config.outlineEnabled && !SessionManager.hasEditedOutline(session)
        if config.outlineEnabled, !makesOutline { appendSessionLog(session, "outline kept: the user edited it") }
        if makesOutline {
            job.stage = .outline
            job.stageStartedAt = Date()
        }
        job.isOutlining = makesOutline
        defer { job.isOutlining = false }
        do {
            var result: SessionOutlineWriter.Result?
            if makesOutline {
                try await checkUsageLimit(.outline, backend: config.llmBackend, config: config, session: session)
                result = try await SessionOutlineWriter.generate(session: session, config: config, complete: complete)
                // Counted also when it is not saved: the call is paid.
                if let result { recordUsage(result.usage, stage: .outline, isNewMeeting: false, config: config) }
                appendSessionLog(session, result == nil ? "outline not made" : "outline made")
            }
            var description = result?.description
            if description == nil {
                description = try await SessionDescriptionWriter.generate(summary: summary, config: config)
            }
            try Task.checkCancellation()
            let extras = result.map { made in
                SessionOutlineWriter.Result(outline: made.outline, description: description, usage: made.usage)
            }
            try saveSummaryExtras(extras, description: description, session: session, stamp: summaryCompletedAt)
        } catch {
            if error is CancellationError || Task.isCancelled {
                appendSessionLog(session, "outline cancelled; the summary is saved")
            } else {
                appendSessionLog(session, "outline not saved: \(error.localizedDescription)")
            }
        }
    }

    /// Write the outline and the description of the summary saved at
    /// `stamp`. A description without an outline goes through the same
    /// check of the summary.
    private func saveSummaryExtras(
        _ result: SessionOutlineWriter.Result?,
        description: String?,
        session: URL,
        stamp: Date,
    ) throws {
        if let result {
            let saved = try SessionManager.saveOutline(result, in: session, summaryCompletedAt: stamp)
            if !saved.outline { appendSessionLog(session, "outline not saved: the transcript or summary changed") }
        } else if let description {
            try SessionManager.saveDescription(description, in: session, summaryCompletedAt: stamp)
        }
    }

    /// Commit `summary.md` and `summarization_meta`. Checks for cancellation
    /// first, like `commitTranscript`.
    ///
    /// The old description goes to the previous version with the old
    /// summary: it describes that summary. The outline belongs to the
    /// transcript, so one that matches `transcript.txt` stays until the new
    /// one comes (with its `outline_meta`); a stale one goes to the previous
    /// version. An outline the user edited always stays (`keptOutlineText`).
    ///
    /// The planned summary (`PendingSpeakerSeparation`) is removed in the same
    /// step: a quit before it is summarized again at the next start, a quit
    /// after it (while the outline is made) is not.
    func commitSummary(_ summary: String, usage: PipelineUsage, session: URL) throws {
        try Task.checkCancellation()
        var files = ["summary.md": summary]
        // A new summary is not the user's edit.
        var meta: [String: Any?] = ["summarization_meta": usage.dict(), SessionManager.summaryEditedKey: nil]
        if let outline = SessionManager.keptOutlineText(session) {
            files[SessionOutline.fileName] = outline
        } else {
            meta.updateValue(nil, forKey: SessionManager.outlineUsageKey)
        }
        var sideFiles: [String: String] = [:]
        if let left = PendingSpeakerSeparation.read(session)?.withoutSummary {
            sideFiles[PendingSpeakerSeparation.fileName] = try left.encoded()
        }
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: files,
            meta: meta,
            sideFiles: sideFiles,
            removedSideFiles: [PendingSpeakerSeparation.fileName],
        )
        // A new summary uses the fixed speakers: no need to offer another.
        dismissSummaryOutdated(session)
    }

    /// Record a failed history run on the session, unless it was cancelled.
    func recordJobFailure(_ result: CLIResult, stage: PipelineStage, session: URL) {
        guard !result.ok, result.error != Self.cancelledError else { return }
        SessionManager.recordFailure(session, SessionFailure(stage: stage, message: result.error))
    }

    /// True while a job reads or writes `session`.
    func isProcessing(_ session: URL) -> Bool {
        runningJob(for: session) != nil
    }

    /// True while a job transcribes `session`.
    func isTranscribing(_ session: URL) -> Bool {
        runningJob(for: session)?.isTranscribing ?? false
    }

    /// True while a job summarizes `session`.
    func isSummarizing(_ session: URL) -> Bool {
        runningJob(for: session)?.isSummarizing ?? false
    }

    /// True while a job makes the outline of `session`: after its summary
    /// is saved, or for an older meeting.
    func isOutlining(_ session: URL) -> Bool {
        runningJob(for: session)?.isOutlining ?? false
    }

    /// Paths of sessions whose outline is being made. A path that leaves the
    /// set marks a new outline on disk.
    var outliningSessionPaths: Set<String> {
        Set(jobs.filter(\.isOutlining).map { Self.pathKey($0.session) })
    }

    /// Summary text streamed so far for `session`.
    func liveSummary(for session: URL) -> String {
        runningJob(for: session)?.liveSummary ?? ""
    }

    /// The transcription progress and live text of `session`'s running job.
    func transcriptionRun(for session: URL) -> TranscriptionRun? {
        runningJob(for: session)?.transcription
    }

    /// Paths of sessions a job transcribes or summarizes now. A path that
    /// leaves the set marks a finished run.
    var activeSessionPaths: Set<String> {
        let active = jobs.filter { $0.isTranscribing || $0.isSummarizing || $0.isFixingSpeakers }
        return Set(active.map { Self.pathKey($0.session) })
    }

    /// True while `session` is recorded, waits for a post-recording answer,
    /// is queued, or is processed. Deleting it then loses the meeting.
    func isSessionInUse(_ session: URL) -> Bool {
        let busy = Array(recordingLaneSessions) + jobs.map(\.session)
        return busy.contains { Self.samePath($0, session) }
    }

    /// Swap the current result of `stage` with the previous version.
    func restorePrevious(_ stage: PipelineStage, session: URL, config: AppConfig) -> CLIResult {
        guard !isProcessing(session) else {
            return CLIResult(ok: false, error: "Wait until the current run of this meeting ends.")
        }
        do {
            try SessionManager.restorePrevious(stage, in: session)
        } catch {
            appendSessionLog(session, "restore previous \(stage.rawValue) failed: \(error.localizedDescription)")
            return CLIResult(ok: false, error: error.localizedDescription)
        }
        appendSessionLog(session, "restored the previous \(stage.rawValue) result")
        if stage == .transcription {
            // Subtitles must match the restored transcript. With no readable
            // transcript, no subtitle file stays.
            let text = SessionManager.namedTranscript(session)
            for line in SubtitleExporter.export(
                transcript: text ?? "",
                to: session,
                formatNames: text == nil ? [] : config.integrations.exportFormats,
            ) {
                appendSessionLog(session, line)
            }
        }
        if let line = MeetingNotesExporter.exportIfEnabled(session: session, config: config) {
            appendSessionLog(session, line)
        }
        return CLIResult(ok: true, error: "")
    }
}
