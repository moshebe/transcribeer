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
    func commitTranscript(
        _ text: String,
        segments: SessionSegments? = nil,
        session: URL,
        config: AppConfig,
        startedAt: Date,
        detectedLanguage: String? = nil,
    ) throws {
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
        try SessionManager.commitResult(.transcription, in: session, files: files, meta: meta)
        for line in SubtitleExporter.export(
            transcript: names.apply(to: text),
            to: session,
            formatNames: config.integrations.exportFormats,
        ) {
            appendSessionLog(session, line)
        }
    }

    /// Stream summary deltas from the LLM, mirroring them into the job's
    /// `liveSummary` for the detail view. When the stream ends with text, generate the
    /// sidebar description and commit `summary.md`, `description.txt` and
    /// `summarization_meta` together. Throws `PipelineResultError.emptySummary`
    /// for an empty reply.
    func streamSummary(
        session: URL,
        transcript: String,
        config: AppConfig,
        prompt: String?,
        job: ProcessingJob,
    ) async throws -> String {
        try Task.checkCancellation()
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
        let extras = try await summaryExtras(
            summary: accumulated,
            transcript: transcript,
            session: session,
            config: config,
        )
        try commitSummary(
            accumulated,
            description: extras.description,
            outline: extras.outline,
            usage: usage,
            session: session,
        )
        return accumulated
    }

    /// The sidebar description and, when the setting is on, the outline.
    /// With an outline, its reply holds the description too; without one
    /// (setting off, or the outline failed) the description call runs as
    /// before. Neither failure fails the summary.
    func summaryExtras(
        summary: String,
        transcript: String,
        session: URL,
        config: AppConfig,
        complete: SessionOutlineWriter.Complete? = nil,
    ) async throws -> (description: String?, outline: SessionOutline?) {
        var outline: SessionOutline?
        if config.outlineEnabled {
            let result = try await SessionOutlineWriter.generate(
                transcript: transcript,
                context: SessionOutlineWriter.context(for: session, config: config),
                config: config,
                complete: complete,
            )
            appendSessionLog(session, result == nil ? "outline not made" : "outline made")
            if let result {
                outline = result.outline
                if let description = result.description { return (description, outline) }
            }
        }
        let description = try await SessionDescriptionWriter.generate(summary: summary, config: config)
        return (description, outline)
    }

    /// Commit `summary.md`, `description.txt`, `outline.json` and
    /// `summarization_meta` together. Checks for cancellation first, like
    /// `commitTranscript`.
    ///
    /// With no new outline, the current `outline.json` stays: it belongs to
    /// the transcript, not to the summary, and its hash tells whether it
    /// still matches. It also goes to the previous version, with the old
    /// summary.
    func commitSummary(
        _ summary: String,
        description: String?,
        outline: SessionOutline? = nil,
        usage: PipelineUsage,
        session: URL,
    ) throws {
        try Task.checkCancellation()
        var files = ["summary.md": summary]
        if let description {
            files["description.txt"] = description
        }
        let outlineURL = session.appendingPathComponent(SessionOutline.fileName)
        if let outline, let data = try? outline.jsonData(), let text = String(data: data, encoding: .utf8) {
            files[SessionOutline.fileName] = text
        } else if let current = try? String(contentsOf: outlineURL, encoding: .utf8) {
            files[SessionOutline.fileName] = current
        }
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: files,
            // A new summary is not the user's edit.
            meta: ["summarization_meta": usage.dict(), SessionManager.summaryEditedKey: nil],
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
            return CLIResult(ok: false, error: "Wait until the current run of this session ends.")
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
