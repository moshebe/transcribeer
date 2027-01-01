import AppKit
import SwiftUI
import TranscribeerCore
import TranscribeerSessions
import WhisperKit

struct SessionDetailView: View {
    let session: Session
    let detail: SessionDetail
    /// Set when the user opened this session from a History search result:
    /// the find bar starts with the query on the tab that holds the match.
    var findRequest: FindRequest?
    let profiles: [String]
    let runner: PipelineRunner
    /// Used to seed the summary model picker with the app-wide default and
    /// to resolve the Ollama host when fetching live model tags.
    let config: AppConfig
    @Binding var statusText: String
    let onRename: (String) -> Void
    let onSaveNotes: (String) -> Void
    let onTranscribe: (TranscribeRequest) -> Void
    let onSummarize: (SummaryRequest) -> Void
    let onOpenDir: () -> Void
    let onDelete: () -> Void
    let onSplit: (TimeInterval) -> Void
    /// Swap the current transcript or summary with its previous version.
    let onRestore: (PipelineStage) -> Void
    let onDismissFailure: () -> Void
    var calendarHooks = SessionCalendarHooks()
    /// The session's tags and the button that edits them, under the header.
    var tagsRow: SessionTagsRow?
    /// Save the speaker names of this session (a rename or its undo).
    var onSetSpeakerNames: (SpeakerNames) -> Void = { _ in }
    /// Ask to fix the speakers of this session (shows the confirmation).
    var onFixSpeakers: () -> Void = {}

    @Environment(\.undoManager) private var undoManager
    /// Writes an edited summary to a session folder; returns an error text.
    var onSaveSummary: SummaryEditState.Save = { _, _ in "Editing is not available here." }
    /// The user ended an edit of the summary; `true` when the file changed.
    var onFinishSummaryEdit: (URL, Bool) -> Void = { _, _ in }
    /// The session folder whose summary is open in the editor, or `nil`.
    var onSummaryEditing: (URL?) -> Void = { _ in }

    /// Everything the detail view wants to override for a single regenerate:
    /// prompt profile, model, and one-shot "focus on X" instructions. A nil
    /// field means "use the app-wide default."
    struct SummaryRequest {
        var profile: String?
        var backend: String?
        var model: String?
        var focus: String?
        var language: TranscriptionLanguage?
    }

    /// Per-call overrides for re-transcribe. `nil` means "use the app-wide
    /// default". `language` is the Whisper-style code, `backend` is the
    /// `TranscriptionBackend` raw value.
    struct TranscribeRequest {
        var language: String?
        var backend: String?
    }

    @State private var name: String = ""
    @State private var notes: String = ""
    @State private var activeTab: Tab = .summary
    @State private var selectedProfile = "default"
    @State private var selectedSummaryModel: SummaryModelOption?
    @State private var summaryFocus: String = ""
    @State private var ollamaModels: [String] = []
    @State private var selectedLanguage: TranscriptionLanguage = .auto
    @State private var summaryLanguage: TranscriptionLanguage = .auto
    @State private var notesEdit = PendingEdit()
    @State private var nameEdit = PendingEdit()
    /// The notes on disk, so showing another session does not save its notes again.
    @State private var savedNotes: String = ""
    @State private var progressStartedAt: Date?
    @State private var etaEstimator = ETAEstimator()
    @State private var showDeleteConfirm = false
    @State private var summaryStartedAt: Date?
    @State private var summaryOptionsOpen = false
    @State private var showSummarySource = false
    /// The open edit of the summary. Internal for `SessionDetailView+SummaryEdit`.
    @State var summaryEdit = SummaryEditState()
    /// Shared audio player VM. Owned here so the transcript rows can seek
    /// the same player instance the `AudioPlayerView` drives.
    @State private var playerVM = AudioPlayerVM()

    // Find (⌘F) state, shared across the summary / transcript / notes tabs.
    @State private var findVisible = false
    @State private var findQuery = ""
    @State private var findIndex = 0
    @FocusState private var findFocused: Bool

    enum Tab: String, CaseIterable, Identifiable {
        case summary = "Summary"
        case transcript = "Transcript"
        case notes = "Notes"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                SessionHeaderView(
                    detail: detail,
                    folder: session.path,
                    calendarHooks: calendarHooksWithSummary,
                    name: $name,
                    onSubmitName: {
                        nameEdit.cancel()
                        onRename(name)
                    },
                    onTranscribe: onTranscribe,
                )
                if let tagsRow { tagsRow }
                failureBanner
                SummaryOutdatedBanner(runner: runner, session: session.path, hasSummary: !detail.summary.isEmpty) {
                    activeTab = .summary
                    summaryOptionsOpen = true
                }
                tabBar
                if showsSummaryOptions { summaryOptions }
                if activeTab == .summary, summaryEdit.isEditing { summaryFormatBar }
            }
            .padding(.top, 20)
            .padding(.bottom, 14)
            .pageColumn()

            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showProgressRow {
                Divider()
                TranscriptionProgressRow(
                    runner: runner,
                    session: session.path,
                    startedAt: progressStartedAt,
                    etaEstimator: etaEstimator,
                )
            }
            if let audioURL = detail.audioURL {
                Divider()
                AudioPlayerView(
                    audioURL: audioURL,
                    vm: playerVM,
                    onSplit: onSplit,
                    isSessionBusy: runner.isSessionInUse(session.path)
                )
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onChange(of: name) { _, newValue in scheduleRename(newValue) }
        .toolbar { sessionToolbar }
        .background {
            Button("Find", action: openFind)
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
        .overlay(alignment: .topTrailing) { findBar }
        .onChange(of: findQuery) { _, _ in findIndex = 0 }
        .onChange(of: activeTab) { _, _ in findIndex = 0 }
        .onChange(of: activeTab) { _, tab in if tab != .summary { finishSummaryEdit() } }
        .onDisappear { finishSummaryEdit() }
        .confirmationDialog(
            SessionDeletionFilter.confirmTitle(names: [detail.name.isEmpty ? session.name : detail.name]),
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible,
        ) {
            Button("Move to Trash", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SessionDeletionFilter.confirmMessage(count: 1))
        }
        .onAppear { syncFields() }
        .onDisappear(perform: saveEdits)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            saveEdits()
        }
        // `.task(id:)` runs on first appear *and* whenever the host changes,
        // so there's no need for a separate plain `.task`.
        .task(id: config.ollamaHost) { await refreshSummaryModels() }
        .onChange(of: session.id) { _, _ in
            // Save what was typed just before the switch. Each edit keeps the
            // session it was typed in, so it never goes to the incoming one
            // (the cause of the sidebar/detail desync bug, commit 5a64318).
            saveEdits()
            // The edit keeps its own session folder too.
            finishSummaryEdit()
            syncFields()
        }
        // Work around the state-sync race where this view is rendered with a
        // new `session` but the parent's `detail` state hasn't caught up yet
        // (parent updates `detail` in its own `.onChange`, which runs after
        // this body). When the detail eventually catches up, re-sync the
        // local editable fields — but only if the user hasn't started typing
        // (local value still matches the previous `detail.*`).
        .onChange(of: detail.name) { oldValue, newValue in
            // Sync model → local state only when the user hasn't made an unsaved
            // edit (i.e. local still matches the previous detail value). This
            // prevents the parent's late update from overwriting an in-flight edit.
            if name == oldValue {
                nameEdit.cancel()
                name = newValue
            }
        }
        .onChange(of: detail.notes) { oldValue, newValue in
            if notes == oldValue {
                savedNotes = newValue
                notes = newValue
            }
        }
        .onChange(of: detail.language) { _, _ in syncLanguage() }
        .onChange(of: showProgressRow) { _, isVisible in
            progressStartedAt = isVisible ? (progressStartedAt ?? Date()) : nil
            if !isVisible { etaEstimator.reset() }
        }
        .onChange(of: isSummarizingThisSession) { _, isActive in
            summaryStartedAt = isActive ? (summaryStartedAt ?? Date()) : nil
            // A summary that is being written cannot be edited.
            if isActive { finishSummaryEdit() }
        }
    }

    private var calendarHooksWithSummary: SessionCalendarHooks {
        var hooks = calendarHooks
        hooks.summarizeAgain = { onSummarize(SummaryRequest()) }
        return hooks
    }

    /// Reset per-session editable state. Called on first load and whenever
    /// the selected session changes so nothing leaks between sessions.
    private func syncFields() {
        defer { applyFindRequest() }
        name = detail.name
        savedNotes = detail.notes
        notes = detail.notes
        summaryFocus = ""
        summaryOptionsOpen = false
        showSummarySource = false
        selectedSummaryModel = defaultSummaryModel
        summaryLanguage = .auto
        syncLanguage()
    }

    private var defaultSummaryModel: SummaryModelOption {
        SummaryModelOption(
            backend: LLMBackend.from(config.llmBackend),
            model: config.llmModel,
        )
    }

    /// Fetch live Ollama tags + combine with the static catalog so the model
    /// picker reflects both cloud models and whatever the user has pulled
    /// locally. Runs on first appearance and when the Ollama host changes.
    private func refreshSummaryModels() async {
        let models = await SummarizationCatalog.fetchOllamaModels(host: config.ollamaHost)
        guard !Task.isCancelled else { return }
        ollamaModels = models
        await ModelsDevService.shared.refreshIfStale()
    }

    private var summaryModelOptions: [SummaryModelOption] {
        var options = SummarizationCatalog.optionsIncludingDefault(
            default: defaultSummaryModel,
            ollamaModels: ollamaModels,
            staticModels: SummarizationCatalog.cloudOptions,
        )
        if let selectedSummaryModel, !options.contains(selectedSummaryModel) {
            options.append(selectedSummaryModel)
        }
        return options
    }

    private func syncLanguage() {
        selectedLanguage = detail.language.map(TranscriptionLanguage.from) ?? .auto
    }

    // MARK: - Debounced rename

    private func scheduleRename(_ newName: String) {
        // Ignore model-driven updates (detail.name sync) — only save user edits.
        guard newName != detail.name else {
            // Typed and taken back: nothing to save.
            nameEdit.cancel()
            return
        }
        nameEdit.schedule(after: .milliseconds(400)) { onRename(newName) }
    }

    /// Save a title and notes that still wait for a pause in typing.
    private func saveEdits() {
        nameEdit.flush()
        notesEdit.flush()
    }

    // MARK: - Tab bar

    private var tabBar: some View {
        HStack(spacing: 12) {
            Picker("", selection: $activeTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer()

            contextualAction
        }
    }

    @ViewBuilder
    private var contextualAction: some View {
        switch activeTab {
        case .summary where summaryEdit.isEditing:
            summaryDoneButton
        case .summary:
            summaryEditButton
            restoreButton(.summarization, busy: isSummarizingThisSession)
            if !summaryText.isEmpty {
                Toggle(
                    "Show Markdown source",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    isOn: $showSummarySource,
                )
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("Show the summary as Markdown text")
            }
            summaryCopyButton
            summaryShareButton
            summaryTabBarAction
        case .transcript:
            restoreButton(.transcription, busy: isTranscribingThisSession || runner.isFixingSpeakers(session.path))
            FixSpeakersStatus(runner: runner, session: session.path)
            transcriptCopyButton
            transcriptShareButton
            RetranscribeMenu(
                config: config,
                language: $selectedLanguage,
                canTranscribe: detail.canTranscribe,
                hasTranscript: !detail.transcript.isEmpty,
                onTranscribe: onTranscribe,
                fixSpeakersUnavailable: fixSpeakersUnavailable,
                onFixSpeakers: onFixSpeakers,
            )
        case .notes: EmptyView()
        }
    }

    // MARK: - Tab content

    @ViewBuilder
    private var tabContent: some View {
        switch activeTab {
        case .summary: summaryView
        case .transcript: transcriptView
        case .notes: notesView
        }
    }

    /// Opens the options for another summary. While one is written, it stops it.
    @ViewBuilder
    private var summaryTabBarAction: some View {
        if isSummarizingThisSession {
            ProgressView().controlSize(.small)
            if let summaryStartedAt {
                Text(summaryStartedAt, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Summarizing")
            }
            Button("Cancel", action: triggerSummarize)
                .help("Cancel the current summary")
        } else if !detail.summary.isEmpty {
            Button("Summarize Again…") { summaryOptionsOpen.toggle() }
                .disabled(!detail.canSummarize)
                .help(detail.canSummarize ? "Choose a focus, a profile, a model and a language" : "Transcribe first")
        }
    }

    private func triggerSummarize() {
        guard !isSummarizingThisSession else {
            runner.cancelProcessing(session.path)
            return
        }
        summaryOptionsOpen = false
        onSummarize(.init(
            profile: selectedProfile == "default" ? nil : selectedProfile,
            backend: selectedSummaryModel?.backend.rawValue,
            model: selectedSummaryModel?.model,
            focus: summaryFocus.trimmingCharacters(in: .whitespacesAndNewlines),
            language: summaryLanguage,
        ))
    }

    @ViewBuilder
    private var summaryView: some View {
        if summaryEdit.isEditing {
            summaryEditor(
                searchQuery: findVisible ? findQuery : "",
                activeOccurrence: findVisible ? clampedIndex(matchCount) : nil,
            )
        } else if summaryText.isEmpty {
            summaryMessage
        } else {
            SummaryMarkdownView(
                text: summaryText,
                showSource: showSummarySource,
                searchQuery: findVisible ? findQuery : "",
                activeOccurrence: findVisible ? clampedIndex(matchCount) : nil,
                onEdit: canEditSummary ? { startSummaryEdit(at: $0) } : nil,
            )
        }
    }

    /// Closes the summary options and the source view, for the editor.
    func closeSummaryPanels() {
        summaryOptionsOpen = false
        showSummarySource = false
    }

    var isSummarizingThisSession: Bool {
        runner.isSummarizing(session.path)
    }

    private var showsSummaryOptions: Bool {
        activeTab == .summary && summaryOptionsOpen && detail.canSummarize && !isSummarizingThisSession
            && !summaryEdit.isEditing
    }

    private var summaryOptions: some View {
        SummaryOptionsCard(
            profiles: profiles,
            modelOptions: summaryModelOptions,
            submitTitle: "Summarize",
            selectedProfile: $selectedProfile,
            selectedModel: $selectedSummaryModel,
            language: $summaryLanguage,
            focus: $summaryFocus,
            onSubmit: triggerSummarize,
        )
    }

    @ViewBuilder
    private var transcriptView: some View {
        let lines = transcriptLines
        if lines.isEmpty {
            transcriptMessage
        } else {
            let match = activeTranscriptMatch(in: lines)
            TranscriptView(
                lines: lines,
                onSeek: { playerVM.seek(to: $0) },
                playheadTime: playerVM.hasAudio ? playerVM.currentTime : nil,
                isStreaming: isStreamingTranscript,
                otherLabel: config.audio.otherLabel,
                searchQuery: findVisible ? findQuery : "",
                activeLineIndex: match?.lineIndex,
                activeOccurrence: match?.occurrence,
                searchToken: findIndex,
                speakerNames: isStreamingTranscript ? SpeakerNames() : detail.speakerNames,
                people: detail.people,
                onRenameSpeaker: isStreamingTranscript || runner.isFixingSpeakers(session.path) ? nil : renameSpeaker,
            )
        }
    }

    private var isTranscribingThisSession: Bool {
        runner.isTranscribing(session.path)
    }

    private var notesView: some View {
        NotesEditor(
            text: $notes,
            searchQuery: findVisible ? findQuery : "",
            activeOccurrence: findVisible ? clampedIndex(matchCount) : nil,
        )
            .pageColumn()
            .onChange(of: notes) { _, newValue in
                guard newValue != savedNotes else {
                    notesEdit.cancel()
                    return
                }
                notesEdit.schedule(after: .milliseconds(500)) {
                    onSaveNotes(newValue)
                    savedNotes = newValue
                }
            }
    }
}

// MARK: - SessionDetailView: status + progress

private extension SessionDetailView {
    /// The last failed run, until dismissed or a later run succeeds. An empty
    /// tab shows its own failure in full, so the banner does not repeat it.
    @ViewBuilder
    var failureBanner: some View {
        if let failure = detail.lastFailure, failure.stage != emptyTabStage {
            SessionFailureBanner(failure: failure, onDismiss: onDismissFailure)
        }
    }

    /// The stage whose missing result the open tab explains.
    var emptyTabStage: PipelineStage? {
        switch activeTab {
        case .summary: summaryText.isEmpty ? .summarization : nil
        case .transcript: transcriptLines.isEmpty ? .transcription : nil
        case .notes: nil
        }
    }

    func message(for stage: PipelineStage) -> SessionDetailLogic.Message {
        SessionDetailLogic.message(.init(
            stage: stage,
            work: runner.work(on: stage, for: session.path),
            failure: detail.lastFailure?.stage == stage ? detail.lastFailure?.message : nil,
            canRun: stage == .summarization ? detail.canSummarize : detail.canTranscribe,
            canTranscribe: detail.canTranscribe,
        ))
    }

    var summaryMessage: some View {
        let message = message(for: .summarization)
        return PanelMessage(title: message.title, detail: message.detail, isFailure: message.isFailure) {
            messageButtons(message, run: triggerSummarize)
            if message.action == .run {
                Button("Options…") { summaryOptionsOpen.toggle() }
            }
        }
    }

    var transcriptMessage: some View {
        let message = message(for: .transcription)
        return PanelMessage(title: message.title, detail: message.detail, isFailure: message.isFailure) {
            messageButtons(message, run: transcribeWithSettings)
        }
    }

    @ViewBuilder
    func messageButtons(_ message: SessionDetailLogic.Message, run: @escaping () -> Void) -> some View {
        if message.isFailure { Button("Dismiss", action: onDismissFailure) }
        switch message.action {
        case .run: Button(message.buttonTitle, action: run).buttonStyle(.borderedProminent)
        case .transcribe: Button(message.buttonTitle, action: transcribeWithSettings).buttonStyle(.borderedProminent)
        case .removeFromQueue: Button(message.buttonTitle) { runner.removeFromQueue(session.path) }
        case .wait: ProgressView().controlSize(.small)
        case .none: EmptyView()
        }
    }

    func transcribeWithSettings() {
        onTranscribe(.init(language: selectedLanguage.whisperCode, backend: nil))
    }

    func restoreButton(_ stage: PipelineStage, busy: Bool) -> some View {
        RestorePreviousButton(
            stage: stage,
            isVisible: detail.restorableStages.contains(stage) && !busy,
            onRestore: onRestore,
        )
    }

    var showProgressRow: Bool {
        SessionDetailLogic.showsProgressRow(
            isTranscribingThisSession: isTranscribingThisSession,
            hasProgress: runner.transcriptionRun(for: session.path)?.progress != nil,
            isModelBusy: runner.transcriptionService.modelState.isBusy,
        )
    }
}

// MARK: - SessionDetailView: speakers

private extension SessionDetailView {
    var fixSpeakersUnavailable: String? {
        SpeakerFixText.unavailable(runner: runner, session: session.path, detail: detail)
    }

    func renameSpeaker(_ label: String, _ name: String?) {
        let folder = session.path
        let store = SpeakerNamesUndo.Store(
            undoManager: undoManager,
            transcript: { SpeakerNamesUndo.transcriptID(in: folder) },
            save: onSetSpeakerNames,
        )
        SpeakerNamesUndo.rename(label, to: name, in: detail.speakerNames, store: store)
    }
}

// MARK: - SessionDetailView: transcript helpers + export

extension SessionDetailView {
    /// The on-disk summary — the canonical store. It stays on screen while a
    /// new one is generated, and is replaced only when that run succeeds.
    /// Only a session with no summary yet shows the LLM stream as it arrives.
    var summaryText: String {
        isStreamingSummary ? runner.liveSummary(for: session.path) : detail.summary
    }

    var isStreamingSummary: Bool {
        isSummarizingThisSession && detail.summary.isEmpty
    }

    /// Live segments replace the view only while there is no transcript yet;
    /// an existing transcript stays until the new one is committed.
    var isStreamingTranscript: Bool {
        isTranscribingThisSession && detail.transcript.isEmpty
    }

    /// Lines to render in the transcript tab.
    ///
    /// While WhisperKit transcribes *this* session for the first time, show
    /// the live segments. For dual-source transcription the speaker label is
    /// already known (self / other); for legacy single-file it shows "…"
    /// until the diarization pass completes.
    var transcriptLines: [TranscriptLine] {
        if isStreamingTranscript {
            let segments = (runner.transcriptionRun(for: session.path)?.liveSegments ?? [])
                .sorted { $0.start < $1.start }
            return segments.enumerated().map { idx, seg in
                TranscriptLine(
                    id: idx,
                    start: seg.start,
                    end: seg.end,
                    speaker: seg.speaker.isEmpty ? "…" : seg.speaker,
                    text: TranscriptFormatter.sanitize(seg.text),
                )
            }
        }
        return TranscriptFormatter.parse(detail.transcript)
    }

    func exportTranscript() {
        export(content: detail.namedTranscript, defaultName: "transcript", ext: "txt")
    }

    func exportSummary() {
        export(content: detail.summary, defaultName: "summary", ext: "md")
    }

    func export(content: String, defaultName: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(detail.name.isEmpty ? defaultName : detail.name).\(ext)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            statusText = "Exported to \(url.lastPathComponent)."
        } catch {
            statusText = "Export failed: \(error.localizedDescription)"
        }
    }
}

// MARK: - SessionDetailView: find (⌘F)

extension SessionDetailView {
    /// Find-bar start state for a session opened from a History search result.
    struct FindRequest: Equatable {
        let query: String
        let tab: Tab
    }
}

private extension SessionDetailView {
    @ViewBuilder
    var findBar: some View {
        if findVisible {
            let count = matchCount
            FindBar(
                query: $findQuery,
                matchCount: count,
                currentIndex: clampedIndex(count),
                onNext: nextMatch,
                onPrev: prevMatch,
                onClose: closeFind,
                focused: $findFocused,
            )
            .padding(12)
        }
    }

    /// Starts the find bar from a History search result. Does not take focus
    /// away from the sidebar list.
    func applyFindRequest() {
        guard let findRequest else { return }
        activeTab = findRequest.tab
        findQuery = findRequest.query
        findVisible = true
    }

    func openFind() {
        findVisible = true
        DispatchQueue.main.async { findFocused = true }
    }

    func closeFind() {
        findVisible = false
        findQuery = ""
        findIndex = 0
    }

    func nextMatch() {
        guard matchCount > 0 else { return }
        findIndex = (findIndex + 1) % matchCount
    }

    func prevMatch() {
        guard matchCount > 0 else { return }
        findIndex = (findIndex - 1 + matchCount) % matchCount
    }

    /// Match count for the currently active tab. Drives the find bar label
    /// and navigation wrap-around.
    var matchCount: Int {
        guard findVisible, !findQuery.isEmpty else { return 0 }
        switch activeTab {
        case .transcript: return transcriptMatchLocations(in: transcriptLines).count
        case .summary:
            return TextMatcher.count(of: findQuery, in: summaryEdit.isEditing ? summaryEdit.text : summaryText)
        case .notes: return TextMatcher.count(of: findQuery, in: notes)
        }
    }

    func clampedIndex(_ count: Int) -> Int {
        count > 0 ? min(findIndex, count - 1) : 0
    }

    /// Flat list of transcript matches in reading order, each tagged with the
    /// line's array index and its occurrence within that line.
    func transcriptMatchLocations(in lines: [TranscriptLine]) -> [(lineIndex: Int, occurrence: Int)] {
        guard !findQuery.isEmpty else { return [] }
        var locations: [(Int, Int)] = []
        for (index, line) in lines.enumerated() {
            let count = TextMatcher.count(of: findQuery, in: line.text)
            for occurrence in 0..<count { locations.append((index, occurrence)) }
        }
        return locations
    }

    func activeTranscriptMatch(in lines: [TranscriptLine]) -> (lineIndex: Int, occurrence: Int)? {
        guard findVisible else { return nil }
        let locations = transcriptMatchLocations(in: lines)
        guard !locations.isEmpty else { return nil }
        return locations[clampedIndex(locations.count)]
    }
}

private extension SessionDetailView {
    @ToolbarContentBuilder
    var sessionToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Export Transcript…", action: exportTranscript)
                    .disabled(detail.transcript.isEmpty)
                Button("Export Summary…", action: exportSummary)
                    .disabled(detail.summary.isEmpty)
                Button("Export Summary as PDF…", action: exportSummaryPDF)
                    .disabled(detail.summary.isEmpty)
                Button("Export Transcript as PDF…", action: exportTranscriptPDF)
                    .disabled(detail.transcript.isEmpty)
                Divider()
                Button("Delete Session…", role: .destructive) {
                    showDeleteConfirm = true
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(runner.isSessionInUse(session.path))
                .help(runner.isSessionInUse(session.path) ? SessionDeletionFilter.inUseHelp : "")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .help("More actions")
            .accessibilityLabel("More actions")

            Button(action: onOpenDir) {
                Image(systemName: "folder")
            }
            .help(FinderReveal.label)
            .accessibilityLabel(FinderReveal.label)
        }
    }
}
