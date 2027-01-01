import AppKit
import os
import SwiftUI
import TranscribeerCore

private let logger = Logger(subsystem: "com.transcribeer", category: "history")

// Existing coordinator view owns history selection, detail, import, and pipeline bindings;
// splitting it safely is a separate refactor from this crash fix.
// swiftlint:disable:next type_body_length
struct HistoryView: View {
    @Binding var config: AppConfig
    let runner: PipelineRunner
    /// Sessions other parts of the app ask this window to select.
    let focus: HistoryFocus

    @State private var sessions: [Session] = []
    @State private var selectedSessionIDs: Set<String> = []
    @State private var detail: SessionDetail?
    @State private var searchText = ""
    /// Content matches for `contentHitsQuery`. Title matches need no search
    /// and show at once; these arrive after the debounce and the index scan.
    @State private var contentHits: [String: HistorySearchHit] = [:]
    @State private var contentHitsQuery = ""
    /// Bumped by `refresh()` so an open search re-runs when files change.
    @State private var sessionsRevision = 0
    @State private var searchService = HistorySearchService()
    @State private var profiles: [String] = ["default"]
    @State private var statusText = ""
    /// One line per file that failed to import. Drives an alert: a toast
    /// hides after a few seconds, too soon to read a list.
    @State private var importFailures: [String] = []
    /// Sessions queued for confirmation — either a right-clicked row or the
    /// entire selection when the user hits Delete with multiple rows selected.
    /// Drives the confirmation dialog so nothing is deleted in a single click.
    @State private var sessionsPendingDeletion: [Session] = []
    @State private var pendingSpeakerFix: PendingSpeakerFix?
    /// Tracks the last session whose detail was actually read from disk so
    /// the `selectedSessionIDs` observer can skip reloads when the effective
    /// single-selection hasn't changed.
    @State private var lastLoadedDetailID: String?
    /// Cached availability for transcription backends. Drives the disabled
    /// state of cloud backends in the sidebar's right-click Transcribe
    /// submenu so users see *why* OpenAI/Gemini are greyed out (no API key)
    /// without having to open Settings first. Refreshed on appear and
    /// whenever the default backend changes in config.
    @State private var transcriptionAvailability = TranscriptionBackendAvailability.localOnly
    @State private var filter = HistoryFilter()
    @State private var filterExpanded = false
    @State private var tagRules = TagRulesStore.load()
    @State private var trashUndo = SessionTrashUndo()
    @Environment(\.undoManager) private var undoManager

    /// Single selection helper — `nil` when zero or multiple rows are selected.
    /// Used to decide whether to render the detail pane or a multi-select
    /// placeholder.
    private var selectedSessionID: String? {
        selectedSessionIDs.count == 1 ? selectedSessionIDs.first : nil
    }

    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                NoticesSection(
                    config: config,
                    transcriptionService: runner.transcriptionService,
                    hebrewDownloader: .shared,
                    openSettings: { SettingsWindow.open($0, with: openWindow) },
                )
                detailPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // After Stop, the recording page fades into the session.
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: recordingPageSession)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                HistoryToasts(trashUndo: trashUndo, statusText: $statusText, onRestore: restore)
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .toolbar { toolbarItems }
        .alert(
            "Some files were not imported",
            isPresented: Binding(get: { !importFailures.isEmpty }, set: { if !$0 { importFailures = [] } }),
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importFailures.joined(separator: "\n"))
        }
        .onAppear {
            refresh()
            profiles = PromptProfileManager.listProfiles()
            DockVisibility.windowDidAppear()
            applyFocusRequest(refreshFirst: false)
        }
        .onChange(of: focus.pendingSessionPath) { _, _ in
            applyFocusRequest()
        }
        .task(id: config.transcriptionBackend) {
            let resolved = await TranscriptionBackendAvailability.resolveInBackground()
            if !Task.isCancelled { transcriptionAvailability = resolved }
        }
        .onDisappear {
            DockVisibility.windowDidDisappear()
        }
        .onChange(of: runner.state) { oldState, newState in
            handleStateChange(from: oldState, to: newState)
        }
        // When a pipeline run (record → transcribe → summarize, or a
        // re-transcribe / re-summarize from this view) finishes for the
        // currently-selected session, reload its detail from disk so the
        // transcript and summary tabs pick up the freshly-written content
        // without waiting on a Task continuation. Closes a race where
        // the session leaves `activeSessionPaths` a
        // render-tick before the Task that launched the run gets to call
        // `loadDetail`, leaving the view showing the pre-run text until
        // the next user action. See tr-9d76.
        .onChange(of: runner.activeSessionPaths) { old, new in
            if !old.subtracting(new).isEmpty { reloadOnPipelineFinish() }
        }
        .onChange(of: selectedSessionIDs) { _, _ in
            reloadForSelectionChange()
        }
        // Refresh the profile dropdown whenever Settings adds, renames, or
        // deletes a profile. Without this the dropdown is stuck on whatever
        // was on disk when the window first opened.
        .onReceive(
            NotificationCenter.default.publisher(for: PromptProfileManager.didChangeNotification)
        ) { _ in
            profiles = PromptProfileManager.listProfiles()
        }
        .onReceive(NotificationCenter.default.publisher(for: TagRulesStore.didChangeNotification)) { _ in
            tagRules = TagRulesStore.load()
            refresh()
        }
    }

    /// Select the session another part of the app asked for (menu bar item,
    /// notification). Refreshes first, so a session that just finished shows up.
    /// `onAppear` has just refreshed, so it passes `refreshFirst: false`.
    private func applyFocusRequest(refreshFirst: Bool = true) {
        guard let path = focus.take() else { return }
        if path == QueueView.selectionTag {
            selectedSessionIDs = [path]
            return
        }
        if refreshFirst { refresh() }
        guard let target = sessions.first(where: { $0.id == path }) else { return }
        // An active filter or search could hide the session. Clear each only then.
        if !filter.matches(target) { filter.clear() }
        searchText = SessionSearch.searchText(
            searchText,
            keepingVisible: target.name,
            hasContentHit: activeContentHits[path] != nil,
        )
        selectedSessionIDs = [path]
        loadDetail(sessionID: path)
    }

    /// Runs the on-disk reload when a session's run just finished.
    private func reloadOnPipelineFinish() {
        // Also without a selection: the row shows a failure of any session.
        refresh()
        if let id = selectedSessionID { loadDetail(sessionID: id) }
    }

    /// Reload detail for selection changes. Skips the disk read when the
    /// same session is still selected (sidebar state can churn without the
    /// active row actually changing — e.g. a transient multi-select that
    /// collapses back to the original single row).
    private func reloadForSelectionChange() {
        let current = selectedSessionID
        guard current != lastLoadedDetailID else { return }
        loadDetail(sessionID: current)
    }

    // MARK: - Toolbar
    //
    // Surfaces the record/stop/cancel controls in the window toolbar so they
    // are always visible regardless of which session (if any) is selected.
    // Users without the menubar icon visible (e.g. when other menu-bar extras
    // push ours behind the notch on MacBook Pros) still have a first-class
    // way to drive the pipeline. The menubar dropdown keeps working exactly
    // as before; this is an additive surface for the same `PipelineRunner`
    // state machine.

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        if AppBuild.isDevBuild {
            ToolbarItem(placement: .navigation) {
                DevBadge()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ToolbarStatusLabel(runner: runner)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
            RecordToolbarButton(runner: runner, config: config) {
                selectedSessionIDs = [QueueView.selectionTag]
            }
            importButton
            settingsButton
        }
    }

    /// Tray-icon next to the primary action — lets users import an existing
    /// audio file (Voice Memos export, Zoom recording, WhatsApp .m4a, anything
    /// AVFoundation can decode) as a new session so they can transcribe it
    /// without re-recording.
    private var importButton: some View {
        Button {
            importAudioFile()
        } label: {
            Image(systemName: "square.and.arrow.down")
        }
        .help("Import audio file…")
        .accessibilityLabel("Import audio file")
        .keyboardShortcut("i", modifiers: .command)
    }

    /// Gear icon next to the primary action — opens the Settings scene. Gives
    /// users a discoverable in-window entry point instead of relying on the
    /// macOS App menu or ⌘, (which aren't obvious if the menu bar extras are
    /// hidden behind the notch).
    private var settingsButton: some View {
        Button {
            SettingsWindow.open(.lastPage, with: openWindow)
        } label: {
            Image(systemName: "gearshape")
        }
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
        .keyboardShortcut(",", modifiers: .command)
    }

    // MARK: - Import

    /// File-picker flow: pick one or more audio files, copy each into a new
    /// session directory under `sessions_dir`, name the session from the
    /// original filename, and select the first imported session in the
    /// sidebar.
    private func importAudioFile() {
        guard let outcome = SessionImportPanel.run(sessionsDir: config.expandedSessionsDir) else { return }
        refresh()
        if let first = outcome.firstImported?.path {
            selectedSessionIDs = [first]
            loadDetail(sessionID: first)
        }
        statusText = outcome.statusText
        importFailures = outcome.failures
    }

    private func handleStateChange(from old: AppState, to new: AppState) {
        // Whenever the pipeline transitions — recording starts, recording
        // ends, transcription finishes — refresh the sidebar list so newly
        // produced sessions and artifacts show up immediately.
        refresh()

        // The recording ended: read the session again, with its notes.
        if old.isRecording, !new.isRecording, let id = selectedSessionID {
            loadDetail(sessionID: id)
        }
        if let id = HistorySelection.afterStateChange(from: old, to: new, currentSession: runner.currentSession) {
            selectedSessionIDs = [id]
            loadDetail(sessionID: id)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        let tagOptions = allTags
        return List(selection: $selectedSessionIDs) {
            QueueSidebarRow(jobCount: runner.jobs.count)
                .tag(QueueView.selectionTag)
            ForEach(SessionGrouper.group(filteredSessions, now: Date()), id: \.title) { group in
                Section(group.title) {
                    ForEach(group.sessions) { session in
                        SessionRow(
                            session: session,
                            queuePosition: runner.queuePosition(of: session.path),
                            matchSnippet: activeContentHits[session.id]?.snippet,
                        )
                            .tag(session.id)
                            .contextMenu { contextMenuItems(for: session, allTags: tagOptions) }
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HistoryFilterPanel(
                filter: $filter,
                isExpanded: $filterExpanded,
                tagOptions: tagOptions,
                peopleOptions: filter.peopleOptions(sessions, limit: Self.peopleShown),
                morePeople: Array(filter.peopleOptions(sessions, limit: .max).dropFirst(Self.peopleShown))
                    .filter { !filter.hasPerson($0) },
            )
            .background(.bar)
        }
        .overlay {
            if showsNoMatch {
                HistoryNoMatchView(query: searchText, filterIsActive: filter.isActive) { filter.clear() }
            }
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search title, notes, summary, transcript…")
        // `.task(id:)` cancels the previous search when the query changes.
        .task(id: SearchTrigger(query: searchText, revision: sessionsRevision)) {
            await runContentSearch()
        }
        .navigationTitle("Transcribeer")
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
        .onDeleteCommand {
            let targets = sessions.filter { selectedSessionIDs.contains($0.id) }
            if !targets.isEmpty { sessionsPendingDeletion = targets }
        }
        .modifier(FixSpeakersConfirmation(pending: $pendingSpeakerFix, runner: runner, config: config) { target, text in
            statusText = text
            refresh()
            if selectedSessionID == target.path { loadDetail(sessionID: target.path) }
        })
        .confirmationDialog(
            deletionDialogTitle,
            isPresented: Binding(
                get: { !sessionsPendingDeletion.isEmpty },
                set: { if !$0 { sessionsPendingDeletion = [] } },
            ),
            titleVisibility: .visible,
        ) {
            Button("Move to Trash", role: .destructive) {
                deleteSessions(sessionsPendingDeletion)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionDialogMessage)
        }
    }

    /// Sidebar right-click menu — Show in Finder, Copy Path, transcribe/summarize
    /// submenus (`SessionContextActions`), then Delete. Built inline because
    /// `contextMenu` accepts a single `@ViewBuilder` closure and inlining
    /// every item bloats the parent `ForEach`.
    @ViewBuilder
    private func contextMenuItems(for session: Session, allTags: [String]) -> some View {
        Button(FinderReveal.label) {
            FinderReveal.reveal(session.path)
        }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.path.path, forType: .string)
        }
        Button("Copy Summary") {
            ClipboardCopier.copySummary(ofSessionAt: session.path)
        }
        .disabled(!session.hasSummary)
        Divider()
        let tagTargets = deletionTargets(for: session)
        SessionTagsMenu(
            allTags: allTags,
            tagLists: tagTargets.map(\.tags),
            onAdd: { addTag($0, to: tagTargets) },
            onRemove: { removeTag($0, from: tagTargets) },
        )
        SessionContextActions(
            session: session,
            profiles: profiles,
            defaultBackend: TranscriptionBackend.from(config.transcriptionBackend),
            availability: transcriptionAvailability,
            isTranscribingThis: runner.isTranscribing(session.path),
            isSummarizingThis: runner.isSummarizing(session.path),
            onTranscribe: { transcribe(session: session, request: $0) },
            onSummarize: { summarize(session: session, request: $0) }
        )
        Button("Fix Speakers…") { pendingSpeakerFix = .make(session, config: config) }
            .disabled(!session.hasAudio || !session.hasTranscript || runner.isSessionInUse(session.path))
        if runner.queuePosition(of: session.path) != nil {
            Button("Remove from Queue") {
                runner.removeFromQueue(session.path)
            }
        }
        Divider()
        let allInUse = deletionTargets(for: session).allSatisfy { runner.isSessionInUse($0.path) }
        Button(deleteMenuTitle(for: session), role: .destructive) {
            sessionsPendingDeletion = deletionTargets(for: session)
        }
        .disabled(allInUse)
        .help(allInUse ? SessionDeletionFilter.inUseHelp : "")
    }

    /// When a right-clicked row is part of the current selection and that
    /// selection includes more than one session, "Delete…" acts on the whole
    /// selection. Otherwise it targets just the clicked row so users don't get
    /// surprise bulk deletions when right-clicking an unrelated row.
    private func deletionTargets(for clicked: Session) -> [Session] {
        if selectedSessionIDs.contains(clicked.id), selectedSessionIDs.count > 1 {
            return sessions.filter { selectedSessionIDs.contains($0.id) }
        }
        return [clicked]
    }

    private func deleteMenuTitle(for clicked: Session) -> String {
        let count = deletionTargets(for: clicked).count
        return count > 1 ? "Delete \(count) Sessions…" : "Delete…"
    }

    private var deletionDialogTitle: String {
        SessionDeletionFilter.confirmTitle(names: sessionsPendingDeletion.map(\.name))
    }

    private var deletionDialogMessage: String {
        SessionDeletionFilter.confirmMessage(count: sessionsPendingDeletion.count)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailPanel: some View {
        if selectedSessionIDs == [QueueView.selectionTag] {
            QueueView(
                runner: runner,
                sessions: sessions,
                config: config,
                onOpenSettings: { SettingsWindow.open(QueueView.settingsDestination, with: openWindow) },
                onTryAgain: tryAgain,
                onDismissFailure: { session in
                    SessionManager.clearFailure(session.path)
                    refresh()
                },
            )
        } else if let recording = recordingPageSession {
            RecordingView(
                runner: runner,
                config: config,
                page: recording,
                onRenamed: refresh,
                onOpenSettings: { SettingsWindow.open($0, with: openWindow) },
            )
            .id(recording.session)
            .transition(.opacity)
        } else if let detail, selectedSessionID != nil,
                  let session = sessions.first(where: { $0.id == detail.sessionID }) {
            // The session comes from the loaded details, not from the selection: for a moment the
            // selection is new and the details are old, and an edit must never mix the two.
            SessionDetailView(
                session: session,
                detail: detail,
                findRequest: findRequest(for: session),
                profiles: profiles,
                runner: runner,
                config: config,
                statusText: $statusText,
                onRename: { newName in
                    SessionManager.setName(session.path, newName)
                    refresh()
                    // Keep `detail.name` in sync with what was just written to
                    // disk. Without this, `detail.name` stays at the pre-edit
                    // value for the entire editing session, causing
                    // `scheduleRename`'s guard (`newName != detail.name`) to
                    // always pass — producing redundant disk writes — and
                    // making the stale value available for the session-switch
                    // guard that was removed from `flushRename`.
                    if selectedSessionID == session.id {
                        loadDetail(sessionID: session.id)
                    }
                },
                onSaveNotes: { newNotes in
                    SessionManager.setNotes(session.path, newNotes)
                    // Re-run an open search so a stale notes snippet goes away.
                    sessionsRevision += 1
                },
                onTranscribe: { request in
                    transcribe(session: session, request: request)
                },
                onSummarize: { request in
                    summarize(session: session, request: request)
                },
                onOpenDir: {
                    FinderReveal.reveal(session.path)
                },
                onDelete: {
                    deleteSessions([session])
                },
                onSplit: { splitTime in
                    splitSession(session, at: splitTime)
                },
                onRestore: { stage in
                    restorePrevious(stage, session: session)
                },
                onDismissFailure: {
                    SessionManager.clearFailure(session.path)
                    refresh()
                    loadDetail(sessionID: session.id)
                },
                calendarHooks: SessionCalendarHooks(config: $config) {
                    refresh()
                    if selectedSessionID == session.id { loadDetail(sessionID: session.id) }
                },
                tagsRow: SessionTagsRow(
                    tags: detail.tags,
                    allTags: allTags,
                    onAdd: { addTag($0, to: [session]) },
                    onRemove: { removeTag($0, from: [session]) },
                ),
                onSetSpeakerNames: { names in
                    runner.setSpeakerNames(names, session: session.path, config: config)
                    // Search finds speaker names: re-run an open search.
                    sessionsRevision += 1
                    if selectedSessionID == session.id { loadDetail(sessionID: session.id) }
                },
                onFixSpeakers: { pendingSpeakerFix = .make(session, config: config) },
            )
        } else if selectedSessionIDs.count > 1 {
            let selected = sessions.filter { selectedSessionIDs.contains($0.id) }
            MultiSelectionPanel(
                count: selectedSessionIDs.count,
                allTags: allTags,
                tagLists: selected.map(\.tags),
                onAdd: { addTag($0, to: selected) },
                onRemove: { removeTag($0, from: selected) },
            )
        } else if sessions.isEmpty {
            ContentUnavailableView(
                "No Sessions Yet",
                systemImage: "mic",
                description: Text("Press Record to start your first session.")
            )
        } else {
            ContentUnavailableView(
                "No Session Selected",
                systemImage: "waveform",
                description: Text("Choose a session from the sidebar, or press Record to start a new one.")
            )
        }
    }

    // MARK: - Helpers

    /// The session to show as the recording page: the selected one, while
    /// it records.
    private var recordingPageSession: HistorySelection.RecordingPage? {
        HistorySelection.recordingPage(runner.state, session: runner.currentSession, selected: selectedSessionID)
    }

    private var filteredSessions: [Session] {
        let hits = activeContentHits
        return sessions.filter { session in
            filter.matches(session) && SessionSearch.matches(
                name: session.name,
                query: searchText,
                tags: session.tags,
                hasContentHit: hits[session.id] != nil,
            )
        }
    }

    /// People shown in the filter before "More…".
    private static let peopleShown = 12

    /// Tags to offer: built-in and rule tags, then the tags in use.
    private var allTags: [String] {
        TagCatalog.allTags(sessions: sessions.map(\.tags), rules: tagRules)
    }

    /// The sidebar says "No meeting matches" when the search or the filter
    /// lists no rows. A search waits for its content scan first.
    private var showsNoMatch: Bool {
        guard !sessions.isEmpty, filteredSessions.isEmpty else { return false }
        if HistorySearchFolding.normalizedQuery(searchText) != nil { return contentHitsQuery == searchText }
        return filter.isActive
    }

    private func addTag(_ tag: String, to targets: [Session]) {
        SessionManager.addTag(tag, to: targets.map(\.path))
        refreshAfterTagChange()
    }

    private func removeTag(_ tag: String, from targets: [Session]) {
        SessionManager.removeTag(tag, from: targets.map(\.path))
        refreshAfterTagChange()
    }

    private func refreshAfterTagChange() {
        refresh()
        if let id = selectedSessionID { loadDetail(sessionID: id) }
    }

    private struct SearchTrigger: Equatable {
        let query: String
        let revision: Int
    }

    /// Content hits for the query the user sees now. Hits of an older query
    /// are ignored so a slow search never shows stale rows.
    private var activeContentHits: [String: HistorySearchHit] {
        contentHitsQuery == searchText ? contentHits : [:]
    }

    /// Find-bar request for the selected session: the query and the tab where
    /// the match is. `nil` when the row matched by title only.
    private func findRequest(for session: Session) -> SessionDetailView.FindRequest? {
        guard let hit = activeContentHits[session.id], let query = HistorySearchFolding.normalizedQuery(searchText)
        else { return nil }
        switch hit.field {
        case .summary: return .init(query: query, tab: .summary)
        case .transcript: return .init(query: query, tab: .transcript)
        case .notes: return .init(query: query, tab: .notes)
        case .title, .participants: return nil
        }
    }

    private func runContentSearch() async {
        let query = searchText
        guard HistorySearchFolding.normalizedQuery(query) != nil else {
            contentHits = [:]
            contentHitsQuery = ""
            return
        }
        // Debounce: a newer keystroke cancels this task during the sleep.
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        let targets = sessions.map { HistorySearchTarget(id: $0.id, path: $0.path) }
        do {
            let hits = try await searchService.search(query: query, in: targets)
            contentHits = hits
            contentHitsQuery = query
        } catch is CancellationError {
            return
        } catch {
            logger.error("history search failed: \(error.localizedDescription)")
        }
    }

    private func refresh() {
        sessionsRevision += 1
        // Local rules only; a session the pipeline still writes waits.
        SessionManager.applyTagRules(sessionsDir: config.expandedSessionsDir, rules: tagRules) { folder in
            runner.isSessionInUse(folder)
        }
        sessions = SessionManager.listSessions(sessionsDir: config.expandedSessionsDir)
        // Drop selections for sessions that no longer exist (e.g. deleted
        // from disk) so the detail pane doesn't show stale rows.
        let existing = Set(sessions.map(\.id)).union([QueueView.selectionTag])
        let pruned = selectedSessionIDs.intersection(existing)
        if pruned != selectedSessionIDs { selectedSessionIDs = pruned }
    }

    private func loadDetail(sessionID: String?) {
        lastLoadedDetailID = sessionID
        guard let sessionID, sessionID != QueueView.selectionTag else {
            detail = nil
            return
        }
        detail = SessionManager.sessionDetail(URL(fileURLWithPath: sessionID), otherLabel: config.audio.otherLabel)
    }

    /// Run `SessionSplitter` on `session` and, when it succeeds, refresh the
    /// sidebar and jump to the freshly created tail session so the user can
    /// immediately see what was moved out.
    private func splitSession(_ session: Session, at splitTime: TimeInterval) {
        statusText = "Splitting recording\u{2026}"
        Task { @MainActor in
            do {
                let new = try await SessionSplitter.split(
                    session: session.path,
                    at: splitTime,
                    sessionsDir: config.expandedSessionsDir,
                    exportFormats: config.integrations.exportFormats
                )
                refresh()
                selectedSessionIDs = [new.path]
                loadDetail(sessionID: new.path)
                statusText = "Split into a new session."
            } catch {
                statusText = "Split failed: \(error.localizedDescription)"
            }
        }
    }

    /// Skips sessions the pipeline still uses: trashing a folder that is
    /// recording or processing loses the meeting.
    private func deleteSessions(_ targets: [Session]) {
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
        refresh()
    }

    /// Put sessions back from the Trash and select a single one.
    private func restore(_ items: [TrashedSession]) {
        guard !items.isEmpty else { return }
        statusText = withAnimation { trashUndo.restore(items) }
        refresh()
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
    private func transcribe(session: Session, request: SessionDetailView.TranscribeRequest) {
        statusText = runner.isProcessingActive ? "Queued…" : ""
        let target = session.path
        Task {
            let result = await runner.transcribeSession(
                target,
                config: config,
                languageOverride: request.language,
                backendOverride: request.backend
            )
            statusText = StatusToastPolicy.text(for: result, stage: .transcription)
            refresh()
            if selectedSessionID == target.path { loadDetail(sessionID: target.path) }
        }
    }

    private func summarize(session: Session, request: SessionDetailView.SummaryRequest) {
        statusText = runner.isProcessingActive ? "Queued…" : "Summarizing…"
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
            statusText = StatusToastPolicy.text(for: result, stage: .summarization)
            refresh()
            if selectedSessionID == target.path { loadDetail(sessionID: target.path) }
        }
    }

    /// Run the failed stage of `session` again with the current settings.
    private func tryAgain(_ session: Session) {
        if session.lastFailure?.stage == .summarization {
            summarize(session: session, request: .init())
        } else {
            transcribe(session: session, request: .init())
        }
    }

    private func restorePrevious(_ stage: PipelineStage, session: Session) {
        let result = runner.restorePrevious(stage, session: session.path, config: config)
        let what = stage == .transcription ? "transcript" : "summary"
        statusText = result.ok ? "Previous \(what) restored." : "Restore failed: \(result.error)"
        refresh()
        if selectedSessionID == session.id { loadDetail(sessionID: session.id) }
    }
}

// MARK: - Session row
//
// `SessionRow` itself lives in `SessionRow.swift` so this file stays under
// SwiftLint's file-length cap. Nothing else moves — the row is internal so
// `HistoryView` can keep referencing it as before.
