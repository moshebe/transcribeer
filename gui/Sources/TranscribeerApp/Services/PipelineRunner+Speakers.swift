import Foundation
import os.log
import TranscribeerCore
import TranscribeerSessions

private let speakersLogger = Logger(subsystem: "com.transcribeer", category: "speakers")

/// "Fix Speakers" and speaker names. Neither sends anything off this Mac.
extension PipelineRunner {
    // MARK: - Fix Speakers

    /// Label the speakers of `session` again. Queued as a job on this Mac:
    /// one at a time, waits while a recording runs, can be stopped.
    func fixSpeakers(_ session: URL, config: AppConfig) async -> CLIResult {
        await runQueued(session, config: config, job: .fixSpeakers)
    }

    /// True while a "Fix Speakers" job runs for `session`.
    func isFixingSpeakers(_ session: URL) -> Bool {
        runningJob(for: session)?.isFixingSpeakers ?? false
    }

    /// Body of a queued "Fix Speakers" job. The old transcript becomes the
    /// previous version; the usage record of the transcription stays.
    func runFixSpeakersJob(_ job: ProcessingJob) async -> CLIResult {
        let session = job.session
        let config = job.item.config
        job.isFixingSpeakers = true
        defer {
            job.isFixingSpeakers = false
            job.transcription.speakerStage = nil
        }
        appendSessionLog(session, "fix speakers start")
        noteLongerSourceRecordings(session)
        do {
            let plan = try SessionManager.speakerFixPlan(session, selfLabel: config.audio.selfLabel).get()
            let text = try await fixedTranscript(plan: plan, session: session, config: config, run: job.transcription)
            try Task.checkCancellation()
            try commitFixedSpeakers(text, session: session, config: config)
            appendSessionLog(session, "fix speakers done")
            return CLIResult(ok: true, error: "")
        } catch {
            if error is CancellationError || Task.isCancelled {
                appendSessionLog(session, "fix speakers cancelled")
                return CLIResult(ok: false, error: Self.cancelledError)
            }
            speakersLogger.error("fix speakers failed: \(error.localizedDescription, privacy: .private)")
            appendSessionLog(session, "fix speakers failed: \(error.localizedDescription)")
            return CLIResult(ok: false, error: error.localizedDescription)
        }
    }

    /// The new transcript text and, for the exact path, its segments.
    func fixedTranscript(
        plan: SpeakerFix.Plan,
        session: URL,
        config: AppConfig,
        run: TranscriptionRun,
    ) async throws -> (text: String, segments: SessionSegments?) {
        guard let micURL = SessionManager.speakerFixAudio(session) else {
            throw SpeakerFix.Unavailable.noMicAudio
        }
        let timing = transcriptionService.readTiming(from: session)
        let micOffset = DualSourceTranscriber.streamOffsets(timing).mic
        let options = TranscriptionService.speakerOptions(from: config)
        let diarize = speakerDiarize
        let observer: @Sendable (DiarizationGate.Stage) -> Void = { stage in
            Task { @MainActor in run.speakerStage = stage }
        }
        let sysURL = SourceAudioFiles.preferredURL(in: session, source: .sys)
        let labeled = try await Task.detached(priority: .userInitiated) {
            if SpeakerFix.needsSilentOtherSide(plan), let sysURL, AudioValidation.hasAudibleSignal(at: sysURL) {
                throw SpeakerFix.Unavailable.otherSideUnknown
            }
            return try await DiarizationGate.$stageObserver.withValue(observer) {
                try await SpeakerFix.run(plan, micURL: micURL, micOffset: micOffset, options: options, diarize: diarize)
            }
        }.valueCancellingOnCancel()
        let result = TranscriptResult(labeled)
        if case .segments = plan { return (result.text, result.segments) }
        return (result.text, nil)
    }

    /// Commit the fixed transcript: the old one becomes the previous
    /// version, a speaker name follows its voice or is dropped, and the
    /// subtitles and meeting notes are made again.
    private func commitFixedSpeakers(
        _ fixed: (text: String, segments: SessionSegments?),
        session: URL,
        config: AppConfig,
    ) throws {
        var files = [SessionFiles.transcriptFile: fixed.text]
        if let segments = fixed.segments {
            files[SessionSegments.fileName] = try segments.encoded()
        }
        let names = SessionManager.speakerNames(session, forNewTranscript: fixed.text)
        // Without `segments`, commitResult moves an old segments.json into the previous version.
        try SessionManager.commitResult(
            .transcription,
            in: session,
            files: files,
            meta: [SpeakerNames.metaKey: names.metaValue],
        )
        refreshTranscriptExports(session: session, config: config)
        if FileManager.default.fileExists(atPath: session.appendingPathComponent(SessionFiles.summaryFile).path) {
            markSummaryOutdated(session, .speakersFixed)
        }
    }

    /// Say in `run.log` that the microphone and system recordings of
    /// `session` are not used, because they are longer than `audio.m4a`.
    func noteLongerSourceRecordings(_ session: URL) {
        guard SourceAudioFiles.outliveMixedAudio(in: session) else { return }
        appendSessionLog(
            session,
            "the microphone and system recordings are longer than audio.m4a (a split by an older version): "
                + "using audio.m4a; the recordings are kept",
        )
    }

    /// True when the speakers of `session` were fixed after its summary.
    func isSummaryOutdated(_ session: URL) -> Bool {
        summaryOutdatedSessions[Self.pathKey(session)] != nil
    }

    func summaryOutdatedReason(_ session: URL) -> SummaryOutdatedReason? {
        summaryOutdatedSessions[Self.pathKey(session)]
    }

    /// Offer a new summary on the page of `session`. Never starts one.
    func markSummaryOutdated(_ session: URL, _ reason: SummaryOutdatedReason) {
        summaryOutdatedSessions[Self.pathKey(session)] = reason
    }

    /// Hide the "Summarize Again…" offer of `session`.
    func dismissSummaryOutdated(_ session: URL) {
        summaryOutdatedSessions.removeValue(forKey: Self.pathKey(session))
    }

    // MARK: - Speaker names

    /// Save the speaker names of `session` (a rename, or its undo).
    /// `transcript.txt` keeps its labels; the subtitles and meeting notes
    /// are made again with the names.
    func setSpeakerNames(_ names: SpeakerNames, session: URL, config: AppConfig) {
        let old = SessionManager.speakerNames(session)
        guard SessionManager.setSpeakerNames(session, names) else { return }
        // The outline was made with the names of the time: its owners follow.
        for label in Set(old.byLabel.keys).union(names.byLabel.keys)
            where old.name(for: label) != names.name(for: label) {
            SessionManager.renameOutlineOwner(old.name(for: label), to: names.name(for: label), in: session)
        }
        // Names are private: the log only says that they changed.
        appendSessionLog(session, "speaker names changed")
        refreshTranscriptExports(session: session, config: config)
    }

    /// Make the subtitle files and the meeting notes again from the current
    /// transcript with its speaker names.
    func refreshTranscriptExports(session: URL, config: AppConfig) {
        let text = SessionManager.namedTranscript(session)
        for line in SubtitleExporter.export(
            transcript: text ?? "",
            to: session,
            formatNames: text == nil ? [] : config.integrations.exportFormats,
        ) {
            appendSessionLog(session, line)
        }
        if let line = MeetingNotesExporter.exportIfEnabled(session: session, config: config) {
            appendSessionLog(session, line)
        }
    }
}

extension Task where Failure == Error {
    /// The task's value; cancelling the caller cancels the task.
    func valueCancellingOnCancel() async throws -> Success {
        try await withTaskCancellationHandler {
            try await value
        } onCancel: {
            cancel()
        }
    }
}
