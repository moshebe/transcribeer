import AppKit
import os
import SwiftUI
import TranscribeerCore
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "history")

// Existing coordinator view owns history selection, detail, import, and pipeline bindings;
// splitting it safely is a separate refactor from this crash fix.
// swiftlint:disable:next type_body_length
struct HistoryView: View {
    @Binding var config: AppConfig
    let runner: PipelineRunner
    /// Sessions other parts of the app ask this window to select.
    let focus: HistoryFocus

    /// Sidebar rows (`HistoryRows`). `rows.revision` re-runs an open search
    /// when files change and makes the sidebar lists again.
    @State var rows = HistoryRows()
    @State var selectedSessionIDs: Set<String> = []
    @State var detail: SessionDetail?
    @State var summaryEditGate = SummaryEditGate()
    @State var searchText = ""
    /// Content matches for `contentHitsQuery`. Title matches need no search
    /// and show at once; these arrive after the debounce and the index scan.
    @State var contentHits: [String: HistorySearchHit] = [:]
    @State var contentHitsQuery = ""
    @State var searchService = HistorySearchService()
    @State private var profiles: [String] = ["default"]
    @State var statusText = ""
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
    @State var lastLoadedDetailID: String?
    /// Cached availability for transcription backends. Drives the disabled
    /// state of cloud backends in the sidebar's right-click Transcribe
    /// submenu so users see *why* OpenAI/Gemini are greyed out (no API key)
    /// without having to open Settings first. Refreshed on appear and
    /// whenever the default backend changes in config.
    @State private var transcriptionAvailability = TranscriptionBackendAvailability.localOnly
    @State var filter = HistoryFilter()
    /// Who is who over all meetings (`PeopleDirectory`).
    @State var people = PeopleBook()
    @State private var editsPeople = false
    @State private var filterExpanded = false
    @State var tagRules = TagRulesStore.load()
    @State var trashUndo = SessionTrashUndo()
    /// Bumped when `contentHits` is set.
    @State var hitsRevision = 0
    @State private var sidebarMemo = HistorySidebarMemo()
    @Environment(\.undoManager) var undoManager

    var sessions: [Session] { rows.sessions }

    /// Single selection helper — `nil` when zero or multiple rows are selected.
    /// Used to decide whether to render the detail pane or a multi-select
    /// placeholder.
    var selectedSessionID: String? {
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
            let finished = old.subtracting(new)
            if !finished.isEmpty { reloadOnPipelineFinish(finished) }
        }
        // A transcript saved before its speakers are separated shows at once.
        .onChange(of: runner.savedTranscript) { _, saved in
            reloadOnPipelineFinish([saved.path])
        }
        // The outline and the description come after the summary is saved.
        .onChange(of: runner.outliningSessionPaths) { old, new in
            let finished = old.subtracting(new)
            if !finished.isEmpty { reloadOnPipelineFinish(finished) }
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
        // A folder changed by hand (Finder, an editor) shows when the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: TagRulesStore.didChangeNotification)) { _ in
            tagRules = TagRulesStore.load()
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: PeopleDirectory.didChangeNotification)) { _ in
            updatePeople()
            refresh()
            if let id = selectedSessionID { loadDetail(sessionID: id) }
        }
        .editedSummaryConfirmation($summaryEditGate.pending) { summarize(session: $0, request: $1, replacesEdit: true) }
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
        // Read this row now: the full read runs off the main thread.
        reloadRows([URL(fileURLWithPath: path)])
        if refreshFirst { refresh() }
        guard let target = sessions.first(where: { $0.id == path }) else { return }
        // An active filter or search could hide the session. Clear each only then.
        if !filter.matches(target, book: people) { filter.clear() }
        searchText = SessionSearch.searchText(
            searchText,
            keepingVisible: target.name,
            hasContentHit: activeContentHits[path] != nil,
        )
        selectedSessionIDs = [path]
        loadDetail(sessionID: path)
    }

    /// Runs the on-disk reload when a session's run just finished.
    private func reloadOnPipelineFinish(_ finished: Set<String>) {
        // Also without a selection: the row shows a failure of any session.
        reloadRows(finished.map { URL(fileURLWithPath: $0) })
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
            .sharedGlassHidden()
        }
        // Its own item: a status is text, not a button, so it has no glass
        // frame (the prompt button keeps one).
        if runner.state != .idle {
            ToolbarItem(placement: .primaryAction) {
                ToolbarStatusLabel(runner: runner)
                    .labelStyle(.titleAndIcon)
            }
            .sharedGlassHidden(!ToolbarStatusLabel.showsButton(for: runner.state))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            RecordToolbarButton(runner: runner, config: config) {
                selectedSessionIDs = [QueueView.selectionTag]
            }
            ImportAudioToolbarButton(action: importAudioFile)
            SettingsToolbarButton()
        }
    }

    // MARK: - Import

    /// File-picker flow: pick one or more audio files, copy each into a new
    /// session directory under `sessions_dir`, name the session from the
    /// original filename, and select the first imported session in the
    /// sidebar.
    private func importAudioFile() {
        guard let outcome = SessionImportPanel.run(sessionsDir: config.expandedSessionsDir) else { return }
        // The first one at once, to select it; the full read adds the others.
        if let first = outcome.firstImported { reloadRows([first]) }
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
            reloadRows([URL(fileURLWithPath: id)])
            selectedSessionIDs = [id]
            loadDetail(sessionID: id)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        let lists = sidebarLists
        let tagOptions = lists.allTags
        return List(selection: $selectedSessionIDs) {
            QueueSidebarRow(jobCount: runner.jobs.count)
                .tag(QueueView.selectionTag)
            if lists.showsNoMatch {
                HistoryNoMatchView(query: searchText, filterIsActive: filter.isActive) { filter.clear() }
                    .selectionDisabled()
            }
            ForEach(lists.groups, id: \.title) { group in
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
                peopleOptions: lists.people,
                morePeople: lists.morePeople,
                duplicates: people.suggestions.count,
                onEditPeople: { editsPeople = true },
            )
            .background(.bar)
        }
        .sheet(isPresented: $editsPeople) { PeopleSheet(book: people) }
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search meetings")
        // `.task(id:)` cancels the previous search when the query changes.
        .task(id: SearchTrigger(query: searchText, revision: rows.revision)) {
            await runContentSearch()
        }
        .navigationTitle("Transcribeer")
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
        .onDeleteCommand {
            let targets = visibleSelection
            if !targets.isEmpty { sessionsPendingDeletion = targets }
        }
        .modifier(FixSpeakersConfirmation(pending: $pendingSpeakerFix, runner: runner, config: config) { target, text in
            statusText = text
            refresh()
            if selectedSessionID == target.path { loadDetail(sessionID: target.path) }
        })
        .confirmationDialog(
            SessionDeletionFilter.confirmTitle(names: sessionsPendingDeletion.map(\.name)),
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
            Text(SessionDeletionFilter.confirmMessage(count: sessionsPendingDeletion.count))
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

    /// The selected rows that the sidebar shows. A filter or a search can hide
    /// a selected row; Delete and the tags must not act on what the user
    /// does not see.
    private var visibleSelection: [Session] {
        sidebarLists.filtered.filter { selectedSessionIDs.contains($0.id) }
    }

    /// When a right-clicked row is part of the current selection and that
    /// selection includes more than one session, "Delete…" acts on the whole
    /// selection. Otherwise it targets just the clicked row so users don't get
    /// surprise bulk deletions when right-clicking an unrelated row.
    private func deletionTargets(for clicked: Session) -> [Session] {
        if selectedSessionIDs.contains(clicked.id), selectedSessionIDs.count > 1 {
            return visibleSelection
        }
        return [clicked]
    }

    private func deleteMenuTitle(for clicked: Session) -> String {
        let count = deletionTargets(for: clicked).count
        return count > 1 ? "Delete \(count) Meetings…" : "Delete…"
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
                    reloadRows([session.path])
                },
            )
        } else if let recording = recordingPageSession {
            RecordingView(
                runner: runner,
                config: config,
                page: recording,
                onRenamed: { refresh() },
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
                    reloadRows([session.path])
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
                    rows.touch()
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
                    reloadRows([session.path])
                    loadDetail(sessionID: session.id)
                },
                calendarHooks: SessionCalendarHooks(config: $config) {
                    reloadRows([session.path])
                    if selectedSessionID == session.id { loadDetail(sessionID: session.id) }
                },
                tagsRow: SessionTagsRow(
                    tags: detail.tags,
                    allTags: sidebarLists.allTags,
                    onAdd: { addTag($0, to: [session]) },
                    onRemove: { removeTag($0, from: [session]) },
                ),
                onSetSpeakerNames: { names in
                    runner.setSpeakerNames(names, session: session.path, config: config)
                    // Search finds speaker names: re-run an open search.
                    rows.touch()
                    if selectedSessionID == session.id { loadDetail(sessionID: session.id) }
                },
                onFixSpeakers: { pendingSpeakerFix = .make(session, config: config) },
                onSaveSummary: SummaryEditGate.save(with: runner),
                onFinishSummaryEdit: { folder, changed in
                    guard changed else { return }
                    runner.finishSummaryEdit(session: folder, config: config)
                    rows.touch()
                    if selectedSessionID == folder.path { loadDetail(sessionID: folder.path) }
                },
                onSummaryEditing: { summaryEditGate.editingSession = $0 },
                onOutlineChanged: { folder in
                    reloadRows([folder])
                    if selectedSessionID == folder.path { loadDetail(sessionID: folder.path) }
                }
            )
        } else if selectedSessionIDs.count > 1 {
            let selected = visibleSelection
            MultiSelectionPanel(
                count: selected.count,
                allTags: sidebarLists.allTags,
                tagLists: selected.map(\.tags),
                onAdd: { addTag($0, to: selected) },
                onRemove: { removeTag($0, from: selected) },
            )
        } else if rows.loaded, sessions.isEmpty {
            ContentUnavailableView(
                "No Meetings Yet",
                systemImage: "mic",
                description: Text("Press Record to record your first meeting.")
            )
        } else {
            ContentUnavailableView(
                "No Meeting Selected",
                systemImage: "waveform",
                description: Text("Choose a meeting from the sidebar, or press Record to start a new one.")
            )
        }
    }

    // MARK: - Helpers

    /// The session to show as the recording page: the selected one, while
    /// it records.
    private var recordingPageSession: HistorySelection.RecordingPage? {
        HistorySelection.recordingPage(runner.state, session: runner.currentSession, selected: selectedSessionID)
    }

    /// Filtered rows, groups, tags and people. Made again only when an input
    /// changes, not on each redraw (`HistorySidebarMemo`).
    private var sidebarLists: HistorySidebarLists {
        sidebarMemo.lists(
            for: .init(
                sessionsRevision: rows.revision,
                filter: filter,
                query: searchText,
                searchedQuery: contentHitsQuery,
                hitsRevision: hitsRevision,
                rules: tagRules,
                book: people,
                today: Calendar.current.startOfDay(for: Date()),
            ),
            sessions: sessions,
            contentHits: activeContentHits,
        )
    }
}

// MARK: - Session row
//
// `SessionRow` itself lives in `SessionRow.swift` so this file stays under
// SwiftLint's file-length cap. Nothing else moves — the row is internal so
// `HistoryView` can keep referencing it as before.
