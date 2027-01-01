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

    /// Body of a queued outline job.
    func runOutlineJob(_ job: ProcessingJob, complete: SessionOutlineWriter.Complete? = nil) async -> CLIResult {
        let session = job.session
        let config = job.item.config
        guard let transcript = try? String(
            contentsOf: session.appendingPathComponent(SessionFiles.transcriptFile),
            encoding: .utf8,
        ) else {
            return CLIResult(ok: false, error: "Transcript file not found")
        }
        appendSessionLog(session, "outline start backend=\(config.llmBackend) model=\(config.llmModel)")
        do {
            guard let result = try await SessionOutlineWriter.generate(
                transcript: transcript,
                context: SessionOutlineWriter.context(for: session, config: config),
                config: config,
                complete: complete,
            ) else {
                appendSessionLog(session, "outline not made")
                return CLIResult(ok: false, error: "The outline could not be made.")
            }
            try Task.checkCancellation()
            try Self.writeOutline(result, to: session)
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

    /// Write `outline.json` in one step, and `description.txt` when the
    /// session has none yet. The description of a summary stays.
    static func writeOutline(_ result: SessionOutlineWriter.Result, to session: URL) throws {
        try SessionFileOps.live.write(
            result.outline.jsonData(),
            session.appendingPathComponent(SessionOutline.fileName),
        )
        let descriptionURL = session.appendingPathComponent(SessionFiles.descriptionFile)
        if let description = result.description, !FileManager.default.fileExists(atPath: descriptionURL.path) {
            try SessionFileOps.live.write(Data(description.utf8), descriptionURL)
        }
        SessionIndexWriter.shared.sessionChanged(session)
    }
}
