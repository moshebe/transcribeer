import CaptureCore
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "silent-audio")

/// Posts and removes the silent-audio notification. A seam so tests do not
/// touch `UNUserNotificationCenter`.
protocol SilentAudioNotifying {
    func post(_ source: SilentSource)
    func remove(_ source: SilentSource)
}

struct SilentAudioNotifier: SilentAudioNotifying {
    func post(_ source: SilentSource) { NotificationManager.notifySilentSource(source) }
    func remove(_ source: SilentSource) { NotificationManager.removeSilentSourceNotification(source) }
}

/// Warns while recording when the microphone or system audio goes silent.
///
/// Reads the capture's `SignalActivity` snapshots once per second, never per
/// buffer, and writes `silentSources` only when the set changes. It only
/// reports: it never stops or changes the recording.
@Observable
@MainActor
final class SilentAudioWatcher {
    /// Sources silent right now. Drives the warning in the menu bar menu.
    private(set) var silentSources: Set<SilentSource> = []

    /// What the meeting detector sees. Set by the app layer.
    @ObservationIgnored var meetingEvidence: @MainActor () -> MeetingEvidence = { .none }
    /// Receives one line per episode edge, for the session run log.
    @ObservationIgnored var log: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private let rule: SilentAudioRule
    @ObservationIgnored private let notifier: SilentAudioNotifying
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private var episodes = SilenceEpisodes()
    @ObservationIgnored private var meetingSince: TimeInterval?
    /// True when the meeting was detected before this recording opened the
    /// mic, so `.micAndApp` cannot come from Transcribeer's own mic use.
    @ObservationIgnored private var meetingPredatesRecording = false
    @ObservationIgnored private var micActivity: (() -> SignalActivity)?
    @ObservationIgnored private var systemActivity: (() -> SignalActivity)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    static let pollInterval: Duration = .seconds(1)

    init(
        rule: SilentAudioRule = SilentAudioRule(),
        notifier: SilentAudioNotifying = SilentAudioNotifier(),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.rule = rule
        self.notifier = notifier
        self.now = now
    }

    func start(mic: SignalActivityMonitor, system: SignalActivityMonitor) {
        watch(mic: mic.snapshot, system: system.snapshot)
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    /// Start watching without the poll loop. `start` uses it; tests call
    /// `tick()` by hand.
    func watch(mic: @escaping () -> SignalActivity, system: @escaping () -> SignalActivity) {
        stop()
        micActivity = mic
        systemActivity = system
        meetingPredatesRecording = meetingEvidence() != .none
    }

    /// Stop watching and take every warning down.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
        micActivity = nil
        systemActivity = nil
        meetingSince = nil
        meetingPredatesRecording = false
        for source in episodes.active { notifier.remove(source) }
        episodes = SilenceEpisodes()
        if !silentSources.isEmpty { silentSources = [] }
    }

    func tick() {
        guard let micActivity, let systemActivity else { return }
        let now = now()
        let evidence = meetingEvidence()
        if evidence == .none { meetingPredatesRecording = false }
        if evidence == .call || (evidence == .micAndApp && meetingPredatesRecording) {
            if meetingSince == nil { meetingSince = now }
        } else {
            meetingSince = nil
        }

        let silent = rule.silentSources(
            mic: micActivity(),
            system: systemActivity(),
            now: now,
            meetingSince: meetingSince
        )
        for change in episodes.update(silent) {
            apply(change)
        }
        if silentSources != episodes.active { silentSources = episodes.active }
    }

    /// Remove warnings left in Notification Center by an earlier run: the
    /// app quit or crashed while a warning was shown.
    nonisolated static func removeLeftoverNotifications(using notifier: SilentAudioNotifying = SilentAudioNotifier()) {
        for source in SilentSource.allCases { notifier.remove(source) }
    }

    private func apply(_ change: SilenceEpisodes.Change) {
        switch change {
        case .began(let source):
            logger.warning("silent source began: \(source.rawValue, privacy: .public)")
            log("silent audio began source=\(source.rawValue)")
            notifier.post(source)
        case .ended(let source):
            logger.info("silent source ended: \(source.rawValue, privacy: .public)")
            log("silent audio ended source=\(source.rawValue)")
            notifier.remove(source)
        }
    }
}
