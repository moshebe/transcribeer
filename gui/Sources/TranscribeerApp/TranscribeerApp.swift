import TranscribeerCore
import os.log
import SwiftUI
import UserNotifications

private let logger = Logger(subsystem: "com.transcribeer", category: "app")

/// Menu items shown while recording.
///
/// Lives in its own `View` so rapidly-changing runner state (elapsed time,
/// Zoom title, participant list) is mirrored into local `@State` via a polling
/// task rather than read directly from `@Observable` properties in the menu
/// body. `MenuBarExtra(style: .menu)` recurses to a stack overflow when the
/// menu body observes state that changes while the menu is open — AppKit
/// synchronously re-requests menu items on each observation, which re-observes,
/// which loops. Polling into `@State` breaks that cycle.
struct RecordingMenuItems: View {
    let runner: PipelineRunner
    @State private var title: String?
    @State private var participants: [String] = []

    var body: some View {
        if let title {
            Label(title, systemImage: "video")
                .accessibilityLabel("Meeting: \(title)")
        }
        if !participants.isEmpty {
            Label(participants.joined(separator: ", "), systemImage: "person.2")
                .accessibilityLabel("Participants: \(participants.joined(separator: ", "))")
        }
        Button {
            runner.stopRecording()
        } label: {
            Label("Stop Recording", systemImage: "stop.circle")
        }
        .task(id: ObjectIdentifier(runner)) {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() {
        let newTitle = runner.liveMeetingTitle
        if newTitle != title { title = newTitle }

        let names = runner.participantsWatcher.snapshot?
            .participants
            .map(\.displayName)
            .filter { !$0.isEmpty } ?? []
        if names != participants { participants = names }
    }
}

@main
struct TranscribeerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var runner = PipelineRunner()
    @State private var meetingDetector = MeetingDetector()
    @State private var scheduler = ScheduledTranscriptionService()
    @State private var config = ConfigManager.load()
    @State private var autoRecordCountdown: AutoRecordCountdown?
    @State private var resourceGovernor = ResourceGovernor()
    @State private var onboardingState = OnboardingState()
    @State var historyFocus = HistoryFocus()
    /// Timestamp of the most recent auto-stop triggered by a meeting-ended
    /// detection. Used to suppress detector flicker that would otherwise
    /// spawn a second session dir seconds after the first one stopped.
    @State private var lastMeetingAutoStopAt: Date?

    var body: some Scene {
        MenuBarExtra {
            menuContent
                .environment(resourceGovernor)
                .onChange(of: runner.state) { _, new in
                    DockTileBadger.setRecording(new.isRecording)
                    openPipelineSheetWindowIfNeeded(new)
                }
        } label: {
            MenuBarIcon(runner: runner)
                .task {
                    onFirstAppear()
                    await ModelsDevService.shared.refreshIfStale()
                }
        }
        .menuBarExtraStyle(.menu)

        Window("Settings", id: SettingsWindow.id) {
            SettingsView(
                config: $config,
                onboardingState: onboardingState,
                applyHotkey: { [appDelegate] cfg in appDelegate.applyHotkey(from: cfg) },
                runner: runner,
            )
            .environment(resourceGovernor)
            .onChange(of: config.scheduledTranscriptionEnabled) { _, _ in
                scheduler.reschedule()
            }
            .onChange(of: config.scheduledTranscriptionHour) { _, _ in
                scheduler.reschedule()
            }
            .onChange(of: config.disableReducedPerformanceMode) { _, newValue in
                resourceGovernor.isThrottlingDisabled = newValue
            }
            .onChange(of: config.concurrency) { _, newValue in
                runner.concurrencyLimits = newValue
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(SettingsWindow.defaultSize)
        .commands { SettingsCommands() }

        Window("History", id: "history") {
            HistoryView(config: $config, runner: runner, focus: historyFocus)
        }
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 900, height: 600)

        Window("Setup", id: "onboarding") {
            OnboardingSheet(
                state: onboardingState,
                config: $config,
                services: .live(transcription: runner.transcriptionService),
                saveConfig: { ConfigManager.save($0) },
                startRecording: startFirstRecording
            )
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // Lightweight window for post-recording / long-recording sheet prompts.
        Window("Recording Action", id: PendingPrompt.windowID) {
            PipelineSheetWindow(runner: runner)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        // The app opens it when it has a question; from the Window menu it was empty.
        .commandsRemoved()
    }

    // MARK: - Menu

    @ViewBuilder
    private var menuContent: some View {
        ResourceStatusBanner()

        if config.zoomEnricherEnabled, !AccessibilityGuard.isTrusted {
            Label(
                "Accessibility not granted — Zoom title & participants disabled",
                systemImage: "exclamationmark.triangle",
            )
            Button("Grant Accessibility…") {
                AccessibilityGuard.prompt()
                AccessibilityGuard.openSystemSettings()
            }
            Divider()
        }

        autoRecordCountdownItems

        switch runner.state {
        case .idle:
            if meetingDetector.inMeeting && autoRecordCountdown == nil {
                let appLabel = meetingDetector.detectedApp?.name ?? "Meeting"
                Button {
                    startRecording(autoStarted: false)
                } label: {
                    Label("Record \(appLabel)", systemImage: "record.circle")
                }
                Divider()
            }
            Button("Start Recording") {
                startRecording(autoStarted: false)
            }

        case .recording:
            SilentAudioWarningItems(watcher: runner.silentAudioWatcher)
            RecordingMenuItems(runner: runner)

        case .awaitingPostRecordingChoice:
            statusLine
            Button("Choose Action…") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: PendingPrompt.windowID)
            }
            recordWhileProcessingItems

        case .transcribing:
            statusLine
            ProcessingMenuItem(runner: runner, showQueue: showQueue)
            recordWhileProcessingItems

        case .awaitingLongRecordingConfirmation:
            statusLine
            Button("Confirm…") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: PendingPrompt.windowID)
            }
            recordWhileProcessingItems

        case .summarizing:
            statusLine
            ProcessingMenuItem(runner: runner, showQueue: showQueue)
            recordWhileProcessingItems

        case .done(let path, _):
            statusLine
            Button("Open Meeting") {
                performCompletion(.primary(sessionPath: path))
            }
            Button(FinderReveal.label) {
                performCompletion(.secondary(sessionPath: path))
            }
            Divider()
            Button("Start Recording") {
                startRecording(autoStarted: false)
            }

        case .error:
            statusLine
            Divider()
            Button("Start Recording") {
                startRecording(autoStarted: false)
            }
        }

        Divider()

        Button("History…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "history")
        }
        OpenSettingsButton(destination: .lastPage) {
            Text("Settings…")
        }
        .keyboardShortcut(",")

        Divider()

        Button("Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    @Environment(\.openWindow) var openWindow

    // MARK: - Lifecycle

    private func onFirstAppear() {
        let sessionsDir = config.expandedSessionsDir
        let ffmpegPath = config.audio.ffmpegPath
        // List interrupted recordings before the sweep runs.
        let toRecover = RecordingRecovery.candidates(sessionsDir: sessionsDir)
        let trashed = SessionManager.gcAbandonedSessions(sessionsDir: sessionsDir)
        if !trashed.isEmpty {
            logger.info(
                "gc: trashed \(trashed.count, privacy: .public) abandoned session(s) at launch",
            )
        }
        // Rebuilds index.jsonl in the background, after the clean-up above.
        SessionIndexWriter.shared.configure(
            sessionsDir: sessionsDir,
            enabled: config.integrations.agentIndexEnabled,
        )
        Task { await runLaunchMaintenance(recovering: toRecover, sessionsDir: sessionsDir, ffmpegPath: ffmpegPath) }
        Task { await runRetentionPeriodically() }
        // Read the History rows once now, so the first History window opens at once.
        Task.detached(priority: .utility) { _ = SessionListCache.shared.load(sessionsDir: sessionsDir) }
        runner.transcriptionService.resourceGovernor = resourceGovernor
        resourceGovernor.isThrottlingDisabled = config.disableReducedPerformanceMode
        runner.concurrencyLimits = config.concurrency
        meetingDetector.start()
        runner.silentAudioWatcher.meetingEvidence = { [meetingDetector] in meetingDetector.evidence }
        showFirstRunOnboardingIfNeeded()

        // Wire notification "Start Recording" action → startRecording
        appDelegate.onRecord = { [runner] in
            Task { @MainActor in
                guard !runner.state.isRecording else { return }
                NotificationManager.cancelMeetingNotification()
                runner.startRecording(config: ConfigManager.load())
            }
        }
        appDelegate.runner = runner
        appDelegate.completions.setHandler { action in
            Task { @MainActor in performCompletion(action) }
        }
        appDelegate.mainWindowRequests.setHandler { _ in
            Task { @MainActor in showMainWindow() }
        }
        appDelegate.onCancelAutoRecord = {
            Task { @MainActor in
                cancelAutoRecordCountdown()
            }
        }

        startMeetingChangeObservation()

        // Register the global open-app hotkey from config.
        appDelegate.applyHotkey(from: config)

        scheduler.start(runner: runner) { ConfigManager.load() }

        // Check if a meeting is already in progress at launch.
        if meetingDetector.inMeeting {
            handleMeetingChange(inMeeting: true)
        }
    }

    /// Observe `meetingDetector.inMeeting` independently of menu visibility.
    ///
    /// The `.onChange` on `menuContent` only fires while the menu is open
    /// (MenuBarExtra `.menu` style re-renders content on demand), so auto-record
    /// won't trigger for users who keep the menu closed. This re-arms after
    /// every observed change for the lifetime of the app.
    private func startMeetingChangeObservation() {
        var last = meetingDetector.inMeeting
        func arm() {
            withObservationTracking {
                _ = meetingDetector.inMeeting
            } onChange: {
                Task { @MainActor in
                    let current = meetingDetector.inMeeting
                    if current != last {
                        last = current
                        handleMeetingChange(inMeeting: current)
                    }
                    arm()
                }
            }
        }
        arm()
    }

    // MARK: - Meeting integration

    /// Pure decision for what a meeting state change implies. Extracted so the
    /// routing can be unit-tested without standing up the full app scene.
    enum MeetingChangeAction: Equatable {
        case noop
        case sendMeetingNotification
        case scheduleAutoRecord
        case cancelCountdown
        case stopRecording
        case cancelCountdownAndStopRecording
    }

    /// Inputs to `meetingChangeAction`. Grouped into a struct so callers stay
    /// under the positional-parameter limit and the decision reads like data.
    struct MeetingChangeInputs: Equatable {
        let inMeeting: Bool
        let isRecording: Bool
        let autoRecordEnabled: Bool
        let hasCountdown: Bool
        let autoStarted: Bool
        /// True when an auto-started recording was stopped recently enough
        /// that a re-detected meeting should be ignored as detector flicker.
        /// See `autoRecordCooldownSeconds`.
        let inAutoRecordCooldown: Bool

        init(
            inMeeting: Bool,
            isRecording: Bool,
            autoRecordEnabled: Bool,
            hasCountdown: Bool,
            autoStarted: Bool,
            inAutoRecordCooldown: Bool = false,
        ) {
            self.inMeeting = inMeeting
            self.isRecording = isRecording
            self.autoRecordEnabled = autoRecordEnabled
            self.hasCountdown = hasCountdown
            self.autoStarted = autoStarted
            self.inAutoRecordCooldown = inAutoRecordCooldown
        }
    }

    /// How long after an auto-stop a re-detected meeting is treated as
    /// detector flicker rather than a fresh meeting. Chosen to cover Zoom's
    /// camera-hysteresis (3s) and mic-debounce (5s) windows with margin — so
    /// the "meeting off → meeting on" bounce during a single join doesn't
    /// spawn a second session dir.
    static let autoRecordCooldownSeconds: TimeInterval = 15

    static func meetingChangeAction(_ inputs: MeetingChangeInputs) -> MeetingChangeAction {
        if inputs.inMeeting {
            if inputs.autoRecordEnabled, !inputs.isRecording, !inputs.hasCountdown,
               !inputs.inAutoRecordCooldown {
                return .scheduleAutoRecord
            }
            if !inputs.isRecording, !inputs.hasCountdown, !inputs.inAutoRecordCooldown {
                return .sendMeetingNotification
            }
            return .noop
        }
        switch (inputs.hasCountdown, inputs.isRecording && inputs.autoStarted) {
        case (true, true): return .cancelCountdownAndStopRecording
        case (true, false): return .cancelCountdown
        case (false, true): return .stopRecording
        case (false, false): return .noop
        }
    }

    private func handleMeetingChange(inMeeting: Bool) {
        if !inMeeting {
            NotificationManager.cancelMeetingNotification()
        }

        let appAllowed = meetingDetector.detectedApp
            .map { config.meetingAutoRecordApps.contains($0.bundleID) } ?? false
        let cooldown = lastMeetingAutoStopAt.map { stoppedAt in
            Date().timeIntervalSince(stoppedAt) < Self.autoRecordCooldownSeconds
        } ?? false
        // On an almost full disk the guard stops a recording after one check.
        // Do not start one by itself there; the user can still record by hand.
        let sessionsDir = URL(fileURLWithPath: config.expandedSessionsDir)
        let diskFull = DiskSpacePolicy.decide(freeBytes: DiskSpacePolicy.freeBytes(at: sessionsDir)) == .stop
        let inputs = MeetingChangeInputs(
            inMeeting: inMeeting,
            isRecording: runner.state.isRecording,
            autoRecordEnabled: config.meetingAutoRecord && appAllowed && !diskFull,
            hasCountdown: autoRecordCountdown != nil,
            autoStarted: runner.meetingAutoStarted,
            inAutoRecordCooldown: cooldown,
        )
        let action = Self.meetingChangeAction(inputs)
        logger.info(
            "meeting change: inMeeting=\(inMeeting, privacy: .public) isRec=\(inputs.isRecording, privacy: .public) auto=\(inputs.autoRecordEnabled, privacy: .public) countdown=\(inputs.hasCountdown, privacy: .public) autoStarted=\(inputs.autoStarted, privacy: .public) → \(String(describing: action), privacy: .public)",
        )

        switch action {
        case .noop:
            break
        case .sendMeetingNotification:
            NotificationManager.sendMeetingNotification(appName: meetingDetector.detectedApp?.name)
        case .scheduleAutoRecord:
            scheduleAutoRecord()
        case .cancelCountdown:
            cancelAutoRecordCountdown()
        case .stopRecording:
            autoStopForMeetingEnd()
        case .cancelCountdownAndStopRecording:
            cancelAutoRecordCountdown()
            autoStopForMeetingEnd()
        }
    }

    private func autoStopForMeetingEnd() {
        let appName = runner.meetingAutoStartContext?.appName ?? "unknown"
        runner.appendRunLog("stop=auto reason=meeting-ended app=\(appName)")
        lastMeetingAutoStopAt = Date()
        runner.stopRecording()
    }

    private func startRecording(autoStarted: Bool, title: String? = nil) {
        NotificationManager.cancelMeetingNotification()
        if !autoStarted {
            cancelAutoRecordCountdown()
        }
        runner.meetingAutoStartContext = autoStarted
            ? PipelineRunner.MeetingAutoStartContext(
                appName: meetingDetector.detectedApp?.name ?? "unknown",
                appBundleID: meetingDetector.detectedApp?.bundleID,
                title: title,
                delaySeconds: max(0, config.meetingAutoRecordDelay),
            )
            : nil
        runner.startRecording(config: config)

        if autoStarted {
            notifyMeetingAutoRecord()
        }
    }

    /// Resolve the best-known meeting title. Zoom uses its AX topic and returns
    /// `nil` when the user has disabled the Zoom enricher, so no AX walk runs.
    /// A Slack huddle always gets a title (see `SlackHuddleTitleReader`).
    /// Other apps return `nil` until dedicated enrichers land.
    private func meetingTitle() async -> String? {
        switch meetingDetector.detectedApp?.bundleID {
        case MeetingDetector.zoomBundleID:
            config.zoomEnricherEnabled ? await ZoomTitleReader.meetingTitle() : nil
        case MeetingDetector.slackBundleID:
            await SlackHuddleTitleReader.meetingTitle()
        default:
            nil
        }
    }

    /// Send a notification announcing auto-record has started.
    /// Briefly waits (up to ~2s) for an enriched meeting title to populate before posting.
    private func notifyMeetingAutoRecord() {
        let session = runner.currentSession
        let appName = runner.meetingAutoStartContext?.appName
        Task { @MainActor in
            for _ in 0..<10 {
                if runner.liveMeetingTitle != nil { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard runner.currentSession == session, runner.state.isRecording else { return }
            NotificationManager.notifyMeetingAutoRecordStarted(
                appName: appName,
                title: runner.liveMeetingTitle,
            )
        }
    }

    // MARK: - Auto-record countdown

    private func scheduleAutoRecord() {
        let delay = max(0, config.meetingAutoRecordDelay)
        logger.info("scheduleAutoRecord delay=\(delay, privacy: .public)s app=\(self.meetingDetector.detectedApp?.name ?? "-", privacy: .public)")
        let countdown = AutoRecordCountdown(secondsRemaining: delay)
        autoRecordCountdown = countdown

        let appName = meetingDetector.detectedApp?.name
        countdown.task = Task { @MainActor in
            await countdown.run(readTitle: meetingTitle) { remaining, title in
                guard autoRecordCountdown === countdown else {
                    countdown.task?.cancel()
                    return
                }
                NotificationManager.showMeetingCountdown(
                    secondsRemaining: remaining,
                    appName: meetingDetector.detectedApp?.name ?? appName,
                    title: title,
                )
            } onStart: { title in
                guard autoRecordCountdown === countdown else { return }
                autoRecordCountdown = nil
                NotificationManager.cancelMeetingCountdown()
                guard meetingDetector.inMeeting, !runner.state.isRecording else { return }
                startRecording(autoStarted: true, title: title)
            }
        }
    }

    private func cancelAutoRecordCountdown() {
        autoRecordCountdown?.task?.cancel()
        autoRecordCountdown = nil
        NotificationManager.cancelMeetingCountdown()
    }
}

private extension TranscribeerApp {
    /// Launch work on old sessions, in order: recover interrupted recordings
    /// (sidecar maintenance acts on sessions with `audio.m4a`), compact
    /// sidecars, queue work left by a quit, then recover sessions that were
    /// still too fresh at launch.
    func runLaunchMaintenance(recovering candidates: [URL], sessionsDir: String, ffmpegPath: String) async {
        await Task.detached(priority: .utility) { SessionSplitter.removeLeftovers(sessionsDir: sessionsDir) }.value
        await RecordingRecovery.runAtLaunch(candidates: candidates)
        await maintainHistoricalAudioSidecars(sessionsDir: sessionsDir, ffmpegPath: ffmpegPath)
        // Speaker separation and a planned summary that a quit or a crash
        // left. After the compaction, so it never reads a file being replaced.
        await runner.resumePendingSpeakerSeparations(sessionsDir: sessionsDir, config: ConfigManager.load())
        await RecordingRecovery.recheckAfterQuietPeriod(sessionsDir: sessionsDir)
    }

    /// Compact raw capture sidecars left over from sessions recorded before
    /// this feature existed (or before ffmpeg was configured). Runs once at
    /// launch as background maintenance; a no-op when there's nothing to do.
    func maintainHistoricalAudioSidecars(sessionsDir: String, ffmpegPath: String) async {
        let report = await SourceSidecarCompressor.maintainHistoricalSessions(
            in: sessionsDir,
            ffmpegPath: ffmpegPath
        )
        guard report.didWork else { return }
        logger.info(
            """
            sidecar maintenance: scanned=\(report.sessionsScanned, privacy: .public) \
            raw_sessions=\(report.sessionsWithRawSidecars, privacy: .public) \
            compressed=\(report.compressedFiles, privacy: .public) \
            removed=\(report.removedFiles, privacy: .public) \
            freed=\(report.bytesFreed, privacy: .public) failures=\(report.failed.count, privacy: .public)
            """
        )
    }
}

// MARK: - Menu helpers

extension TranscribeerApp {
    /// Shown while earlier recordings are processing: how many are still
    /// waiting, and a way to start the next meeting's recording right away.
    @ViewBuilder
    private var recordWhileProcessingItems: some View {
        if runner.queuedSessionCount > 0 {
            Text("\(runner.queuedSessionCount) more waiting to process")
        }
        Divider()
        Button(meetingDetector.inMeeting
            ? "Record \(meetingDetector.detectedApp?.name ?? "Meeting")"
            : "Start Recording"
        ) {
            startRecording(autoStarted: false)
        }
    }

    /// Countdown row and its cancel button while an auto-record waits to start.
    @ViewBuilder
    private var autoRecordCountdownItems: some View {
        if let countdown = autoRecordCountdown {
            Label("Auto-recording in \(countdown.secondsRemaining)s", systemImage: "timer")
            Button {
                cancelAutoRecordCountdown()
            } label: {
                Label("Cancel Auto-Record", systemImage: "xmark.circle")
            }
            Divider()
        }
    }

    /// Status row for the current state: plain words and an SF Symbol, no emoji.
    @ViewBuilder
    private var statusLine: some View {
        // Read the progress only while transcribing: the menu must not observe
        // a value that changes in other states (see `RecordingMenuItems`).
        let progress = runner.state == .transcribing ? runner.transcriptionProgress : nil
        if let line = MenuStatusLine.forState(runner.state, progress: progress, summary: runner.processingSummary) {
            line.label
        }
    }

    /// Open History with the Queue selected.
    private func showQueue() {
        historyFocus.request(sessionPath: QueueView.selectionTag)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "history")
    }

    /// Open the pipeline-sheet window when the runner enters a state that
    /// requires user input. The window hosts `PipelineSheetWindow` which
    /// renders the appropriate sheet based on runner state.
    private func openPipelineSheetWindowIfNeeded(_ state: AppState) {
        switch state {
        case .awaitingPostRecordingChoice, .awaitingLongRecordingConfirmation:
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: PendingPrompt.windowID)
        default:
            break
        }
    }
}

// MARK: - Completion actions

extension TranscribeerApp {
    /// Run a menu bar or notification action on a finished session.
    @MainActor
    func performCompletion(_ action: CompletionAction) {
        action.perform(
            focus: historyFocus,
            openHistoryWindow: {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "history")
            },
            reveal: { FinderReveal.reveal($0) }
        )
    }
}

// MARK: - Retention

extension TranscribeerApp {
    /// How often opt-in retention re-checks old sessions while the app runs.
    private static let retentionInterval: Duration = .seconds(6 * 3600)

    /// Apply the retention policy at launch and then periodically. Re-reads
    /// config each pass so toggling it in Settings takes effect without a
    /// relaunch; the sweep itself runs off the main actor.
    private func runRetentionPeriodically() async {
        while !Task.isCancelled {
            let config = ConfigManager.load()
            if config.retention.enabled {
                let sessionsDir = config.expandedSessionsDir
                let settings = config.retention
                await Task.detached(priority: .utility) {
                    RetentionService.sweep(sessionsDir: sessionsDir, settings: settings)
                }.value
            }
            try? await Task.sleep(for: Self.retentionInterval)
        }
    }
}

// MARK: - Main window and first recording

private extension TranscribeerApp {
    func showFirstRunOnboardingIfNeeded() {
        guard onboardingState.shouldShowOnboarding else { return }
        openWindow(id: "onboarding")
    }

    /// Show History, or the setup wizard while setup is not finished.
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: onboardingState.shouldShowOnboarding ? "onboarding" : "history")
    }

    /// The last step of the setup: record, and show the recording page, so
    /// the user sees that it works.
    func startFirstRecording() {
        guard !runner.state.isRecording else { return }
        runner.startRecording(config: ConfigManager.load())
        appDelegate.mainWindowRequests.deliver(())
    }
}
