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

    @Environment(\.undoManager) var undoManager
    /// Writes an edited summary to a session folder; returns why it did not.
    var onSaveSummary: SummaryEditState.Save = { _, _, _ in .error("Editing is not available here.") }
    /// The user ended an edit of the summary; `true` when the file changed.
    var onFinishSummaryEdit: (URL, Bool) -> Void = { _, _ in }
    /// The session folder whose summary is open in the editor, or `nil`.
    var onSummaryEditing: (URL?) -> Void = { _ in }
    /// The outline of a session folder changed on disk (an edit or its undo).
    var onOutlineChanged: (URL) -> Void = { _ in }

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
    @State var notes: String = ""
    // Not private: `SessionDetailView+Outline` changes these.
    @State var activeTab: Tab = .summary
    @State private var selectedProfile = "default"
    @State private var selectedSummaryModel: SummaryModelOption?
    @State private var summaryFocus: String = ""
    @State private var ollamaModels: [String] = []
    @State var selectedLanguage: TranscriptionLanguage = .auto
    @State private var summaryLanguage: TranscriptionLanguage = .auto
    @State var notesEdit = PendingEdit()
    @State var nameEdit = PendingEdit()
    /// The notes on disk, so showing another session does not save its notes again.
    @State private var savedNotes: String = ""
    @State private var progressStartedAt: Date?
    @State private var etaEstimator = ETAEstimator()
    @State var showDeleteConfirm = false
    @State private var summaryStartedAt: Date?
    @State var summaryOptionsOpen = false
    @State private var showSummarySource = false
    /// The open edit of the summary. Internal for `SessionDetailView+SummaryEdit`.
    @State var summaryEdit = SummaryEditState()
    /// Shared audio player VM. Owned here so the transcript rows can seek
    /// the same player instance the `AudioPlayerView` drives.
    @State var playerVM = AudioPlayerVM()
    /// Where the transcript scrolls after a click on an outline time.
    @State var transcriptJump: TranscriptJump?
    /// The outline item open in a text field (`SessionDetailView+Outline`).
    @State var outlineEdit = OutlineEditState()
    @State var confirmNewOutline = false

    // Find (⌘F) state, shared across the summary / transcript / notes tabs.
    @State var findVisible = false
    @State var findQuery = ""
    @State var findIndex = 0
    @FocusState var findFocused: Bool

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
                outlinePanel
                failureBanner
                SummaryOutdatedBanner(runner: runner, session: session.path, hasSummary: !detail.summary.isEmpty) {
                    activeTab = .summary
                    summaryOptionsOpen = true
                }
                tabBar
                if showsSummaryOptions { summaryOptions }
                if activeTab == .summary, summaryEdit.isEditing { summaryFormatBar }
                if activeTab == .summary, summaryEdit.summaryReplaced { summaryReplacedBanner }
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
        .onDisappear { finishOutlineEdit() }
        .editedOutlineConfirmation($confirmNewOutline, session: session.path) { makeNewOutline(replacesEdit: true) }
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
            finishOutlineEdit()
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

    func triggerSummarize() {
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
                jump: transcriptJump,
                speakerNames: isStreamingTranscript ? SpeakerNames() : detail.speakerNames,
                people: detail.people,
                onRenameSpeaker: isStreamingTranscript || runner.isFixingSpeakers(session.path) ? nil : renameSpeaker,
            )
        }
    }

    var isTranscribingThisSession: Bool {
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
