import AppKit
import os
import SwiftUI
import TranscribeerCore
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "history")

// MARK: - HistoryView: tags, loading and pipeline actions

extension HistoryView {
    func addTag(_ tag: String, to targets: [Session]) {
        SessionManager.addTag(tag, to: targets.map(\.path))
        refreshAfterTagChange(targets)
    }

    func removeTag(_ tag: String, from targets: [Session]) {
        SessionManager.removeTag(tag, from: targets.map(\.path))
        refreshAfterTagChange(targets)
    }

    func refreshAfterTagChange(_ targets: [Session]) {
        reloadRows(targets.map(\.path))
        if let id = selectedSessionID { loadDetail(sessionID: id) }
    }

    struct SearchTrigger: Equatable {
        let query: String
        let revision: Int
    }

    /// Content hits for the query the user sees now. Hits of an older query
    /// are ignored so a slow search never shows stale rows.
    var activeContentHits: [String: HistorySearchHit] {
        contentHitsQuery == searchText ? contentHits : [:]
    }

    /// Find-bar request for the selected session: the query and the tab where
    /// the match is. `nil` when the row matched by title only.
    func findRequest(for session: Session) -> SessionDetailView.FindRequest? {
        guard let hit = activeContentHits[session.id], let query = HistorySearchFolding.normalizedQuery(searchText)
        else { return nil }
        switch hit.field {
        case .summary: return .init(query: query, tab: .summary)
        case .transcript: return .init(query: query, tab: .transcript)
        case .notes: return .init(query: query, tab: .notes)
        case .title, .participants: return nil
        }
    }

    func runContentSearch() async {
        let query = searchText
        guard HistorySearchFolding.normalizedQuery(query) != nil else {
            contentHits = [:]
            contentHitsQuery = ""
            hitsRevision += 1
            return
        }
        // Debounce: a newer keystroke cancels this task during the sleep.
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        let targets = sessions.map { HistorySearchTarget(id: $0.id, path: $0.path) }
        do {
            let hits = try await searchService.search(query: query, in: targets)
            contentHits = hits
            contentHitsQuery = query
            hitsRevision += 1
        } catch is CancellationError {
            return
        } catch {
            logger.error("history search failed: \(error.localizedDescription)")
        }
    }

    /// Read the whole list again, off the main thread. Rows of folders that
    /// did not change come from `SessionListCache`. Use it when folders may
    /// have come or gone; for an edit of known sessions use `reloadRows`.
    ///
    /// `applyRules` is off for the read after the tag rules wrote: one more
    /// read shows the new tags, and a rule can never start a loop.
    func refresh(applyRules: Bool = true) {
        let token = rows.startRead()
        let sessionsDir = config.expandedSessionsDir
        let rules = applyRules ? tagRules : nil
        Task {
            let listing = await Task.detached(priority: .userInitiated) {
                SessionListCache.shared.load(sessionsDir: sessionsDir, rules: rules)
            }.value
            switch rows.outcome(of: token) {
            case .drop: return
            case .readAgain: refresh(applyRules: applyRules)
            case .apply:
                rows.apply(listing.sessions)
                updatePeople()
                pruneSelection()
                // Tag rules write `meta.json` on the main thread like every other
                // edit, in short steps. A session the pipeline still writes waits.
                let tags = await TagRuleBackfill.run(listing.needTagRules, rules: tagRules) { dir in
                    runner.isSessionInUse(dir)
                }
                if !tags.changed.isEmpty { refresh(applyRules: false) }
            }
        }
    }

    /// Read only the rows of `dirs` again, at once. Tag rules run on them
    /// first, as in a full read.
    func reloadRows(_ dirs: [URL]) {
        for dir in dirs where !runner.isSessionInUse(dir) {
            SessionManager.applyTagRules(dir, rules: tagRules)
        }
        rows.replaceRows(dirs)
        updatePeople()
        pruneSelection()
    }

    /// The names of people follow the rows and the user's choices.
    func updatePeople() {
        // Before the first full read the rows are one or two meetings: not enough to know people.
        guard rows.loaded else { return }
        let book = PeopleDirectory.shared.update(sessionsDir: config.expandedSessionsDir, sessions: sessions)
        guard book != people else { return }
        people = book
        filter.follow(book)
    }

    /// Drop selections for sessions that no longer exist (e.g. deleted
    /// from disk) so the detail pane doesn't show stale rows.
    func pruneSelection() {
        let existing = Set(sessions.map(\.id)).union([QueueView.selectionTag])
        let pruned = selectedSessionIDs.intersection(existing)
        if pruned != selectedSessionIDs { selectedSessionIDs = pruned }
    }

    func loadDetail(sessionID: String?) {
        lastLoadedDetailID = sessionID
        guard let sessionID, sessionID != QueueView.selectionTag else {
            detail = nil
            return
        }
        detail = SessionManager.sessionDetail(URL(fileURLWithPath: sessionID), selfLabel: config.audio.selfLabel)
    }

    /// Run `SessionSplitter` on `session` and, when it succeeds, refresh the
    /// sidebar and jump to the freshly created tail session so the user can
    /// immediately see what was moved out.
    func splitSession(_ session: Session, at splitTime: TimeInterval) {
        statusText = "Splitting recording\u{2026}"
        Task { @MainActor in
            do {
                let new = try await SessionSplitter.split(
                    session: session.path,
                    at: splitTime,
                    sessionsDir: config.expandedSessionsDir,
                    exportFormats: config.integrations.exportFormats,
                    isInUse: { runner.isSessionInUse(session.path) },
                )
                runner.markSummaryOutdated(session.path, .split)
                reloadRows([session.path, new])
                selectedSessionIDs = [new.path]
                loadDetail(sessionID: new.path)
                statusText = "Split into a new meeting."
            } catch {
                statusText = "Split failed: \(error.localizedDescription)"
            }
        }
    }

    /// Skips sessions the pipeline still uses: trashing a folder that is
    /// recording or processing loses the meeting.
    func deleteSessions(_ targets: [Session]) {
        let (deletable, inUse) = SessionDeletionFilter.split(targets) { runner.isSessionInUse($0.path) }
        var trashed: [TrashedSession] = []
        var failed: [String] = []
        for session in deletable {
            if let item = SessionTrash.moveToTrash(session.path, name: session.name) {
                trashed.append(item)
                selectedSessionIDs.remove(session.id)
            } else {
                failed.append(session.name)
            }
        }
        let deleted = trashed.count
        withAnimation {
            trashUndo.offer(trashed, undoManager: undoManager) { restore($0) }
        }
        if deleted > 0, detail != nil, selectedSessionID == nil {
            detail = nil
        }
        let skipped = SessionDeletionFilter.skippedMessage(count: inUse.count) ?? ""
        // The Undo toast says what moved; the status toast only what failed.
        let deletedText = failed.isEmpty ? "" : SessionDeletionFilter.deletedMessage(deleted: deleted, failed: failed)
        statusText = [deletedText, skipped]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        reloadRows(deletable.map(\.path))
    }

    /// Put sessions back from the Trash and select a single one.
    func restore(_ items: [TrashedSession]) {
        guard !items.isEmpty else { return }
        statusText = withAnimation { trashUndo.restore(items) }
        reloadRows(items.map(\.original))
        if items.count == 1, let item = items.first, sessions.contains(where: { $0.id == item.original.path }) {
            selectedSessionIDs = [item.original.path]
            loadDetail(sessionID: item.original.path)
        }
    }

    // MARK: - Pipeline actions

    // Shared pipeline entry points for the detail-pane buttons and the
    // sidebar right-click submenus. Status text + post-run detail reload
    // mirror the original closure wiring; the `selectedSessionID` check is
    // a backstop — the primary refresh is `onChange(of: runner.…Session)`.
    func transcribe(session: Session, request: SessionDetailView.TranscribeRequest) {
        statusText = runner.isProcessingActive ? StatusToastPolicy.queued : ""
        let target = session.path
        Task {
            let result = await runner.transcribeSession(
                target,
                config: config,
                languageOverride: request.language,
                backendOverride: request.backend
            )
            showResult(StatusToastPolicy.text(for: result, stage: .transcription), of: session)
            reloadRows([target])
            if selectedSessionID == target.path { loadDetail(sessionID: target.path) }
        }
    }

    func summarize(session: Session, request: SessionDetailView.SummaryRequest, replacesEdit: Bool = false) {
        if let blocked = summaryEditGate.block(session, request, replacesEdit: replacesEdit) {
            statusText = blocked
            return
        }
        statusText = runner.isProcessingActive ? StatusToastPolicy.queued : ""
        let target = session.path
        let overrides = PipelineRunner.SummarizeOverrides(
            backend: request.backend,
            model: request.model,
            focus: request.focus,
            language: request.language
        )
        Task {
            let result = await runner.summarizeSession(
                target,
                config: config,
                profile: request.profile,
                overrides: overrides
            )
            showResult(SummaryEditGate.statusText(for: result, replacesEdit: replacesEdit), of: session)
            reloadRows([target])
            if selectedSessionID == target.path { loadDetail(sessionID: target.path) }
        }
    }

    /// Show how a job ended. Its meeting is named when its page is not open.
    private func showResult(_ text: String, of session: Session) {
        guard selectedSessionID != session.id else {
            statusText = text
            return
        }
        let name = sessions.first { $0.id == session.id }?.name ?? session.name
        statusText = StatusToastPolicy.naming(name, text)
    }

    /// Run the failed stage of `session` again with the current settings.
    func tryAgain(_ session: Session) {
        if session.lastFailure?.stage == .summarization {
            summarize(session: session, request: .init())
        } else {
            transcribe(session: session, request: .init())
        }
    }

    func restorePrevious(_ stage: PipelineStage, session: Session) {
        let result = runner.restorePrevious(stage, session: session.path, config: config)
        let what = stage == .transcription ? "transcript" : "summary"
        statusText = result.ok ? "Previous \(what) restored." : "Restore failed: \(result.error)"
        reloadRows([session.path])
        if selectedSessionID == session.id { loadDetail(sessionID: session.id) }
    }
}
