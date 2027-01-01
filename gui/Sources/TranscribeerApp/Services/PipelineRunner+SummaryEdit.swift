import Foundation

// MARK: - Summary edited by the user

extension PipelineRunner {
    /// Save the user's edit of `session`'s summary. Refused while a job
    /// summarizes the session: the job replaces the file when it ends. Also
    /// refused when the summary on disk is not `base`, the one the edit
    /// started from (`SummaryEditError.summaryReplaced`).
    func saveEditedSummary(
        _ text: String,
        session: URL,
        basedOn base: SessionManager.SummaryBase? = nil,
    ) -> SummarySaveFailure? {
        guard !isSummarizing(session) else {
            return .error("A new summary is being written. Your edit was not saved.")
        }
        do {
            try SessionManager.saveEditedSummary(text, in: session, basedOn: base)
        } catch SummaryEditError.summaryReplaced {
            appendSessionLog(session, "edited summary not saved: another summary is on disk")
            return .replaced
        } catch {
            appendSessionLog(session, "saving the edited summary failed: \(error.localizedDescription)")
            return .error(error.localizedDescription)
        }
        return nil
    }

    /// The user chose the edited text over the summary that replaced it: the
    /// text becomes the summary, and the other one the previous version.
    func useEditedSummary(_ text: String, session: URL) -> SummarySaveFailure? {
        guard !isSummarizing(session) else {
            return .error("A new summary is being written. Your edit was not saved.")
        }
        do {
            try SessionManager.commitEditedSummary(text, in: session)
        } catch {
            appendSessionLog(session, "saving the edited summary failed: \(error.localizedDescription)")
            return .error(error.localizedDescription)
        }
        appendSessionLog(session, "the user put back the edited summary")
        return nil
    }

    /// After the user ends an edit: export the notes again, so the export
    /// folder has the edited summary.
    func finishSummaryEdit(session: URL, config: AppConfig) {
        appendSessionLog(session, "the user edited the summary")
        if let line = MeetingNotesExporter.exportIfEnabled(session: session, config: config) {
            appendSessionLog(session, line)
        }
    }

    // MARK: Open edits

    /// The page tells the runner how to save an open edit of `session`'s
    /// summary; `nil` when the edit ends.
    func setSummaryEditSaver(_ save: (@MainActor () -> Void)?, for session: URL) {
        summaryEditSavers[Self.pathKey(session)] = save
    }

    /// Save the open edit of `session`'s summary now, before a job marks the
    /// summary as running: the text becomes the previous version.
    func saveOpenSummaryEdit(_ session: URL) {
        summaryEditSavers[Self.pathKey(session)]?()
    }
}
