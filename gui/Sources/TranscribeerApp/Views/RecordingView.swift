import AppKit
import CaptureCore
import SwiftUI

/// Feeds `RecordingPage` from the pipeline: clock, title, live levels,
/// warnings and notes of the recording that runs now.
struct RecordingView: View {
    let runner: PipelineRunner
    let config: AppConfig
    let page: HistorySelection.RecordingPage
    /// Called after the title was saved, so the sidebar shows it.
    let onRenamed: () -> Void
    let onOpenSettings: (SettingsDestination) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var levels = LiveLevelMonitor()
    @State private var isWindowVisible = false
    @State private var title = ""
    @State private var savedTitle = ""
    @State private var titleSaveTask: Task<Void, Never>?
    @State private var micDevice = ""

    private var session: URL { page.session }
    private var startedAt: Date { page.startedAt }

    /// Level reads per second. Fewer with Reduce Motion: the bar then jumps
    /// with no animation, so a slow rate is calmer.
    private var pollInterval: Duration {
        reduceMotion ? .milliseconds(250) : .milliseconds(66)
    }

    var body: some View {
        RecordingPage(
            startedAt: startedAt,
            stoppedAt: runner.recordingStopRequestedAt,
            title: $title,
            notes: Binding(
                get: { runner.recordingNotes.text },
                set: { runner.recordingNotes.update($0) },
            ),
            mic: levels.mic,
            system: levels.system,
            micDevice: micDevice,
            appName: runner.meetingAutoStartContext?.appName,
            plan: RecordingPageText.plan(config: config),
            isLive: isWindowVisible,
            onStop: runner.stopRecording,
            onDiscard: runner.discardRecording,
            onCommitTitle: saveTitle,
            onOpenAudioSettings: { onOpenSettings(.microphone) },
            onOpenPrivacySettings: openPrivacySettings,
            onChangePlan: { onOpenSettings(.afterRecording) },
        )
        .background { WindowVisibilityReader(isVisible: $isWindowVisible) }
        // Runs only while the window is on screen and the capture is live.
        .task(id: LevelTaskID(visible: isWindowVisible, hasCapture: runner.liveCapture != nil, rate: pollInterval)) {
            guard isWindowVisible, let capture = runner.liveCapture else { return }
            await levels.run(
                capture: capture,
                silent: { [watcher = runner.silentAudioWatcher] in watcher.silentSources },
                interval: pollInterval,
            )
        }
        .task(id: session) {
            loadTitle()
            micDevice = Self.micDeviceName(uid: config.audio.inputDeviceUID)
        }
        .onChange(of: runner.liveMeetingTitle) { _, _ in
            // The meeting app gave a title. Show it unless the user types one.
            if title == savedTitle { loadTitle() }
        }
        .onChange(of: title) { _, _ in scheduleTitleSave() }
        .onDisappear { saveTitle() }
    }

    private struct LevelTaskID: Equatable {
        let visible: Bool
        let hasCapture: Bool
        let rate: Duration
    }

    // MARK: - Title

    private func loadTitle() {
        let name = SessionManager.readMeta(session)["name"] as? String ?? ""
        title = name
        savedTitle = name
    }

    /// Save a short while after typing stops, so a crash keeps the title.
    private func scheduleTitleSave() {
        titleSaveTask?.cancel()
        titleSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            saveTitle()
        }
    }

    private func saveTitle() {
        titleSaveTask?.cancel()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty field keeps the old name: a session needs one to show.
        guard !trimmed.isEmpty, trimmed != savedTitle else { return }
        SessionManager.setName(session, trimmed)
        savedTitle = trimmed
        onRenamed()
    }

    // MARK: - Devices and settings

    /// The name of the microphone the capture uses: the chosen one when it is
    /// connected, else the system default.
    static func micDeviceName(uid: String) -> String {
        let inputs = AudioDevices.availableInputDevices()
        if !uid.isEmpty, let chosen = inputs.first(where: { $0.uid == uid }) {
            return chosen.name
        }
        let defaultID = AudioDevices.defaultInputDeviceID()
        return inputs.first { $0.id == defaultID }?.name ?? "System default microphone"
    }

    private func openPrivacySettings() {
        guard let link = PermissionsCatalog.requirement(for: .systemAudio)?.settingsURL,
              let url = URL(string: link)
        else { return }
        NSWorkspace.shared.open(url)
    }
}
