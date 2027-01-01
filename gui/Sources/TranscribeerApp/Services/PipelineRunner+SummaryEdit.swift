import Foundation

// MARK: - Summary edited by the user

extension PipelineRunner {
    /// Save the user's edit of `session`'s summary. Refused while a job
    /// summarizes the session: the job replaces the file when it ends.
    func saveEditedSummary(_ text: String, session: URL) -> CLIResult {
        guard !isSummarizing(session) else {
            return CLIResult(ok: false, error: "A new summary is being written. Your edit was not saved.")
        }
        do {
            try SessionManager.saveEditedSummary(text, in: session)
        } catch {
            appendSessionLog(session, "saving the edited summary failed: \(error.localizedDescription)")
            return CLIResult(ok: false, error: error.localizedDescription)
        }
        return CLIResult(ok: true, error: "")
    }

    /// After the user ends an edit: export the notes again, so the export
    /// folder has the edited summary.
    func finishSummaryEdit(session: URL, config: AppConfig) {
        appendSessionLog(session, "the user edited the summary")
        if let line = MeetingNotesExporter.exportIfEnabled(session: session, config: config) {
            appendSessionLog(session, line)
        }
    }
}
