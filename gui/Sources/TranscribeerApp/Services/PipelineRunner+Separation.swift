import Foundation
import os.log
import TranscribeerCore
import TranscribeerSessions

private let separationLogger = Logger(subsystem: "com.transcribeer", category: "speaker-separation")

/// Speaker separation as a second step, for "separate the voices on the
/// microphone" (`diarize_mic_multiuser`).
///
/// A transcription saves its transcript at once with one label for the
/// microphone, and the work left with it (`PendingSpeakerSeparation`). Then
/// the job gives back its transcription place (a cloud place is not held
/// while a recording runs), waits for a place on this Mac, and labels
/// `segments.json` again as "Fix Speakers" does. The new labels replace the
/// old ones in place: Restore Previous still shows the transcript from
/// before the transcription, so the user sees one result.
///
/// Summary rule: a planned summary always comes after the separation, in the
/// same job, so it gets the final labels and is paid for once. While the
/// separation waits for a recording, the job holds no place in any lane.
/// A quit or a crash keeps the file, and the next start queues the rest.
///
/// Stop ends the job: the transcript stays, with one label for the
/// microphone, and no summary is written. A failed separation keeps the
/// transcript too, and the planned summary still runs.
extension PipelineRunner {
    /// Why the separated labels were not saved.
    enum SeparationError: LocalizedError {
        case transcriptChanged

        var errorDescription: String? {
            switch self {
            case .transcriptChanged: "The transcript changed while the speakers were separated."
            }
        }
    }

    /// The work left after `text` is saved, or `nil` when no separation
    /// follows: the setting is off, there is no microphone file, or no
    /// segment comes from the microphone.
    static func separationToFollow(
        text: String,
        segments: SessionSegments?,
        session: URL,
        config: AppConfig,
        names: SpeakerNames,
    ) -> PendingSpeakerSeparation? {
        guard config.audio.diarizeMicMultiuser,
              segments?.segments.contains(where: { $0.source == .mic }) == true,
              SourceAudioFiles.preferredURL(in: session, source: .mic) != nil
        else { return nil }
        // The transcript that the new one replaces becomes the previous version.
        let hasOldTranscript = FileManager.default.fileExists(
            atPath: session.appendingPathComponent(SessionFiles.transcriptFile).path,
        )
        return PendingSpeakerSeparation(
            transcriptSHA256: PendingSpeakerSeparation.digest(text),
            summarize: false,
            namesBefore: hasOldTranscript ? SessionManager.speakerNames(session).byLabel : nil,
            namesSaved: names.byLabel,
        )
    }

    // MARK: - The step

    /// Separate the speakers of the saved transcript. Returns `false` when
    /// the user stopped it; the transcript then stays as it is.
    func separateSpeakers(_ job: ProcessingJob, pending: PendingSpeakerSeparation) async -> Bool {
        let session = job.session
        let config = job.item.config
        transcriptSaved(session)
        if job.stage != .separation {
            await advance(job, to: .separation)
        }
        job.isFixingSpeakers = true
        defer {
            job.isFixingSpeakers = false
            job.transcription.speakerStage = nil
        }
        appendSessionLog(session, "speaker separation start")
        do {
            try Task.checkCancellation()
            let plan = try SessionManager.speakerFixPlan(session, otherLabel: config.audio.otherLabel).get()
            guard case .segments = plan else { throw SpeakerFix.Unavailable.notMappable }
            let fixed = try await fixedTranscript(plan: plan, session: session, config: config, run: job.transcription)
            try Task.checkCancellation()
            try commitSeparatedSpeakers(fixed, pending: pending, session: session, config: config)
            appendSessionLog(session, "speaker separation done")
        } catch {
            if error is CancellationError || Task.isCancelled {
                appendSessionLog(session, "speaker separation cancelled; the transcript stays")
                PendingSpeakerSeparation.remove(from: session)
                return false
            }
            separationLogger.error("speaker separation failed: \(error.localizedDescription, privacy: .private)")
            appendSessionLog(session, "speaker separation failed; the transcript stays: \(error.localizedDescription)")
            markSeparated(pending, session: session)
        }
        return true
    }

    /// Replace the labels of the saved transcript in place. Speaker names
    /// carry from the transcript that the user named: the one before the
    /// transcription, or the saved one when the user named a speaker while
    /// the separation waited.
    private func commitSeparatedSpeakers(
        _ fixed: (text: String, segments: SessionSegments?),
        pending: PendingSpeakerSeparation,
        session: URL,
        config: AppConfig,
    ) throws {
        let transcriptURL = session.appendingPathComponent(SessionFiles.transcriptFile)
        let saved = (try? String(contentsOf: transcriptURL, encoding: .utf8)) ?? ""
        guard pending.belongs(to: saved) else { throw SeparationError.transcriptChanged }

        let current = SessionManager.speakerNames(session)
        let names: SpeakerNames
        let previousURL = SessionManager.previousDir(session).appendingPathComponent(SessionFiles.transcriptFile)
        if let before = pending.namesBefore, current.byLabel == pending.namesSaved,
           let old = try? String(contentsOf: previousURL, encoding: .utf8) {
            names = SpeakerNames(before)
                .carried(from: TranscriptParser.parse(old), to: TranscriptParser.parse(fixed.text))
        } else {
            names = current.carried(from: TranscriptParser.parse(saved), to: TranscriptParser.parse(fixed.text))
        }

        var files = [SessionFiles.transcriptFile: fixed.text]
        if let segments = fixed.segments {
            files[SessionSegments.fileName] = try segments.encoded()
        }
        var sideFiles: [String: String] = [:]
        if pending.summarize {
            var left = pending
            left.separated = true
            left.transcriptSHA256 = PendingSpeakerSeparation.digest(fixed.text)
            sideFiles[PendingSpeakerSeparation.fileName] = try left.encoded()
        }
        try SessionManager.commitResult(
            .transcription,
            in: session,
            files: files,
            meta: [SpeakerNames.metaKey: names.metaValue],
            asNewVersion: false,
            sideFiles: sideFiles,
        )
        if !pending.summarize {
            PendingSpeakerSeparation.remove(from: session)
        }
        refreshTranscriptExports(session: session, config: config)
    }

    /// The separation is over without new labels: keep only the planned summary.
    private func markSeparated(_ pending: PendingSpeakerSeparation, session: URL) {
        guard pending.summarize, PendingSpeakerSeparation.current(in: session) != nil else {
            PendingSpeakerSeparation.remove(from: session)
            return
        }
        var left = pending
        left.separated = true
        do {
            try left.encoded().write(to: PendingSpeakerSeparation.url(in: session), atomically: true, encoding: .utf8)
        } catch {
            separationLogger.error("pending speakers write failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Tell the History page to show the saved transcript now, before the
    /// separation ends.
    private func transcriptSaved(_ session: URL) {
        savedTranscript = SavedTranscript(path: Self.pathKey(session), count: savedTranscript.count + 1)
    }

    // MARK: - After a quit

    /// Body of a queued `.separateSpeakers` job: the separation, then the
    /// planned summary.
    func runSeparateSpeakersJob(_ job: ProcessingJob, summarize: Bool) async -> CLIResult {
        let session = job.session
        let config = job.item.config
        guard let pending = PendingSpeakerSeparation.current(in: session) else { return CLIResult(ok: true, error: "") }
        guard await separateSpeakers(job, pending: pending) else {
            return CLIResult(ok: false, error: Self.cancelledError)
        }
        guard summarize else {
            await finishSession(session, config: config, outcome: .transcriptReady, job: job)
            return CLIResult(ok: true, error: "")
        }
        await advance(job, to: .summary)
        let logger = SessionLogger(logPath: session.appendingPathComponent("run.log"))
        let outcome = await performSummarization(job, logger: logger)
        PendingSpeakerSeparation.remove(from: session)
        await finishSession(session, config: config, outcome: outcome, job: job)
        return CLIResult(ok: true, error: "")
    }

    /// Queue the work that a quit or a crash left (`PendingSpeakerSeparation`).
    /// A separation and its summary run as one job. When only the summary is
    /// left, it is queued as a summary. Returns the sessions queued.
    @discardableResult
    func resumePendingSpeakerSeparations(sessionsDir: String, config: AppConfig) async -> [URL] {
        let found = await Task.detached(priority: .utility) {
            PendingSpeakerSeparation.sessions(in: sessionsDir)
                .compactMap { session in PendingSpeakerSeparation.current(in: session).map { (session, $0) } }
        }.value
        var queued: [URL] = []
        for (session, pending) in found where !isSessionInUse(session) {
            let item: QueuedSession
            if pending.separated {
                // Only the summary is left: an ordinary summary job.
                PendingSpeakerSeparation.remove(from: session)
                item = QueuedSession(
                    session: session,
                    config: config,
                    job: .summarize(profile: pending.promptProfile, overrides: .init()),
                )
            } else {
                item = QueuedSession(
                    session: session,
                    config: config,
                    job: .separateSpeakers(summarize: pending.summarize),
                    promptProfile: pending.promptProfile,
                )
            }
            if enqueueProcessing(item) {
                appendSessionLog(session, "queued the work left from before the quit")
                queued.append(session)
            }
        }
        return queued
    }
}

/// The last transcript that was saved before its speakers were separated.
/// The History page reloads when it changes.
struct SavedTranscript: Equatable {
    var path = ""
    var count = 0
}
