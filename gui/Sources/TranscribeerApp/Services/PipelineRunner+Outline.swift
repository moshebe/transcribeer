import Foundation
import os.log
import TranscribeerSessions

private let outlineLogger = Logger(subsystem: "com.transcribeer", category: "outline")

/// Outlines for older sessions: queued jobs that read the transcript and
/// write `outline.json` only. The summary and its previous version stay
/// as they are. The user starts them from Settings; they never start by
/// themselves.
extension PipelineRunner {
    /// Queue an outline job for each session. Returns how many were queued
    /// (a session that already has an outline job is skipped).
    @discardableResult
    func enqueueOutlines(_ sessions: [URL], config: AppConfig) -> Int {
        sessions.reduce(0) { count, session in
            count + (enqueueProcessing(QueuedSession(session: session, config: config, job: .outline)) ? 1 : 0)
        }
    }

    /// Queue "Make a New Outline…" for one session from its page.
    /// `replacesEdit`: the user confirmed that it replaces their edited
    /// outline. Returns `false` when an outline job for it already waits.
    @discardableResult
    func enqueueNewOutline(_ session: URL, config: AppConfig, replacesEdit: Bool) -> Bool {
        var item = QueuedSession(session: session, config: config, job: .outline)
        item.replacesEditedOutline = replacesEdit
        return enqueueProcessing(item)
    }

    /// True while an outline job for `session` waits or runs.
    func hasOutlineJob(_ session: URL) -> Bool {
        jobs.contains { $0.item.job.kind == .outline && Self.samePath($0.session, session) }
    }

    /// Outline jobs queued or running.
    var outlineJobCount: Int {
        jobs.count { $0.item.job.kind == .outline }
    }

    /// Stop every outline job: waiting ones leave the queue, running ones
    /// are cancelled. Other jobs go on.
    func stopOutlineJobs() {
        for job in jobs where job.item.job.kind == .outline {
            cancel(job)
        }
    }

    static let outlineEditedError = "You edited the outline while a new one was made, so your outline stays."

    /// Body of a queued outline job. The AI gets the transcript with the
    /// speaker names; the outline keeps the hash of `transcript.txt`.
    func runOutlineJob(_ job: ProcessingJob, complete: SessionOutlineWriter.Complete? = nil) async -> CLIResult {
        let session = job.session
        let config = job.item.config
        guard FileManager.default.fileExists(atPath: session.appendingPathComponent(SessionFiles.transcriptFile).path)
        else {
            return CLIResult(ok: false, error: "Transcript file not found")
        }
        appendSessionLog(session, "outline start backend=\(config.llmBackend) model=\(config.llmModel)")
        job.isOutlining = true
        defer { job.isOutlining = false }
        do {
            try await checkUsageLimit(.outline, backend: config.llmBackend, config: config, session: session)
            guard let result = try await SessionOutlineWriter.generate(
                session: session,
                config: config,
                complete: complete,
            ) else {
                appendSessionLog(session, "outline not made")
                return CLIResult(ok: false, error: "The outline could not be made.")
            }
            // Counted also when it is not saved: the call is paid.
            recordUsage(result.usage, stage: .outline, isNewMeeting: false, config: config)
            try Task.checkCancellation()
            let replacesEdit = job.item.replacesEditedOutline
            let saved = try SessionManager.saveOutline(
                result,
                in: session,
                summaryCompletedAt: nil,
                replacesEditedOutline: replacesEdit,
            )
            guard saved.outline else {
                if !replacesEdit, SessionManager.hasEditedOutline(session) {
                    appendSessionLog(session, "outline not saved: the user edited the outline")
                    return CLIResult(ok: false, error: Self.outlineEditedError)
                }
                appendSessionLog(session, "outline not saved: the transcript changed")
                return CLIResult(ok: false, error: "The transcript changed while the outline was made.")
            }
            appendSessionLog(session, "outline made")
            return CLIResult(ok: true, error: "")
        } catch {
            if error is CancellationError || Task.isCancelled {
                appendSessionLog(session, "outline cancelled")
                return CLIResult(ok: false, error: Self.cancelledError)
            }
            outlineLogger.error("outline write failed: \(error.localizedDescription, privacy: .private)")
            appendSessionLog(session, "outline failed: \(error.localizedDescription)")
            return CLIResult(ok: false, error: error.localizedDescription)
        }
    }
}
