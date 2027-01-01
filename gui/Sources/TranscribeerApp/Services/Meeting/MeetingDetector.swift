import AppKit
import Foundation
import os

/// Observes camera and microphone activation and correlates with running meeting apps
/// to decide whether the user is currently in a meeting.
///
/// Detection rules:
/// - **Mic active for ≥5s** + a known meeting app in the running apps list → detect
///   with trigger `.micAndApp`.
/// - Camera activity can sustain an existing detection, but never starts one.
/// - Zoom stays detected until its meeting-only helper exits, including while muted
///   or while the camera is off. Other apps also use mic/camera release to detect the end.
/// - Apps with an `audioProcessPrefix` (Slack) count only while their own processes
///   record and play audio, confirmed on two checks. They end when those processes
///   stop using audio, even while the app keeps running. See `AppAudioActivity`.
///
/// Mic alone never triggers (too noisy — voice memos, FaceTime audio apps, etc.).
@Observable
@MainActor
final class MeetingDetector {
    // Published state — observed by SwiftUI.
    private(set) var inMeeting = false
    private(set) var detectedApp: MeetingApp?
    private(set) var trigger: MeetingDetectionTrigger?

    // Dependencies.
    private let audioSource: any AudioSignalSource
    private let cameraSource: any CameraSignalSource
    private let processSource: any ProcessLifecycleSource
    private let audioActivitySource: any ProcessAudioActivitySource
    private let timing: Timing
    private let sleep: Sleep
    /// Known apps in priority order — earlier entries win when multiple are running.
    private let prioritizedApps: [MeetingAppEntry]
    /// User-supplied bundle IDs, lowest priority after all known apps.
    private let customBundleIDs: [String]

    // Monitoring tasks.
    private var micStreamTask: Task<Void, Never>?
    private var cameraStreamTask: Task<Void, Never>?
    private var processStreamTask: Task<Void, Never>?
    private var micDebounceTask: Task<Void, Never>?
    private var cameraHysteresisTask: Task<Void, Never>?
    private var endGraceTask: Task<Void, Never>?
    /// Watchdog that polls `runningSnapshot()` while in-meeting. Backstop for
    /// missed `NSWorkspace.didTerminateApplicationNotification` events — in
    /// practice Zoom's `CptHost` helper sometimes quits without firing the
    /// notification, leaving the detector stuck in-meeting forever.
    private var endProcessPollTask: Task<Void, Never>?

    // Internal state.
    private var isCameraRunning = false
    private var isMicRunning = false
    private var micActiveAt: Date?
    /// Process whose termination ends the current detection. Set when detection
    /// begins with a known app.
    private var endProcessBundleID: String?
    /// Set when the current detection ends on audio release (see
    /// `MeetingAppEntry.audioProcessPrefix`).
    private var endAudioPrefix: String?
    /// Audio-gated app seen in a call on the last check, waiting for a second
    /// check to confirm it. A single check can catch a short sound, such as a
    /// notification played while the user records a voice clip.
    private var pendingAudioCallBundleID: String?

    var evidence: MeetingEvidence {
        guard inMeeting else { return .none }
        return trigger == .camera || hasMeetingOnlySignal ? .call : .micAndApp
    }

    /// True when something other than the mic flag tells us the meeting is
    /// still on: a meeting-only helper process, or the app's own call audio.
    private var hasMeetingOnlySignal: Bool {
        endAudioPrefix != nil || (endProcessBundleID != nil && endProcessBundleID != detectedApp?.bundleID)
    }

    private let logger = Logger(subsystem: "com.transcribeer", category: "meeting-detector")

    init(
        audioSource: (any AudioSignalSource)? = nil,
        cameraSource: (any CameraSignalSource)? = nil,
        processSource: (any ProcessLifecycleSource)? = nil,
        audioActivitySource: (any ProcessAudioActivitySource)? = nil,
        apps: [MeetingAppEntry] = MeetingDetector.defaultMeetingApps,
        customBundleIDs: [String] = [],
        timing: Timing = .standard,
        sleep: Sleep? = nil,
    ) {
        self.audioSource = audioSource ?? CoreAudioSignalSource()
        self.cameraSource = cameraSource ?? CoreMediaIOSignalSource()
        self.processSource = processSource ?? NSWorkspaceProcessLifecycleSource()
        self.audioActivitySource = audioActivitySource ?? CoreAudioProcessActivitySource()
        self.timing = timing
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }

        let selfBundle = Bundle.main.bundleIdentifier ?? "com.transcribeer"
        self.prioritizedApps = apps.filter { $0.bundleID != selfBundle }
        self.customBundleIDs = customBundleIDs.filter { $0 != selfBundle }
    }

    // MARK: - Lifecycle

    func start() {
        guard micStreamTask == nil else { return }
        logger.info("meeting detector started")

        let micSignals = audioSource.signals
        micStreamTask = Task { [weak self] in
            for await active in micSignals {
                guard !Task.isCancelled else { break }
                await self?.handleMicSignal(active)
            }
        }

        let cameraSignals = cameraSource.signals
        cameraStreamTask = Task { [weak self] in
            for await active in cameraSignals {
                guard !Task.isCancelled else { break }
                self?.handleCameraSignal(active)
            }
        }

        let processEvents = processSource.events
        processStreamTask = Task { [weak self] in
            for await event in processEvents {
                guard !Task.isCancelled else { break }
                self?.handleProcessEvent(event)
            }
        }

        // Evaluate current state in case something is already running at launch.
        if audioSource.isActive {
            isMicRunning = true
            micActiveAt = Date()
            scheduleMicDebounce()
        }
        if cameraSource.isActive { handleCameraSignal(true) }
    }

    func stop() {
        micStreamTask?.cancel()
        cameraStreamTask?.cancel()
        processStreamTask?.cancel()
        micDebounceTask?.cancel()
        cameraHysteresisTask?.cancel()
        endGraceTask?.cancel()
        endProcessPollTask?.cancel()
        micStreamTask = nil
        cameraStreamTask = nil
        processStreamTask = nil
        micDebounceTask = nil
        cameraHysteresisTask = nil
        endGraceTask = nil
        endProcessPollTask = nil

        // Clear the mic state first, so `endDetection` does not re-arm a scan.
        micActiveAt = nil
        pendingAudioCallBundleID = nil
        isCameraRunning = false
        isMicRunning = false
        if inMeeting {
            endDetection()
        }
    }

    // MARK: - Camera handling

    private func handleCameraSignal(_ active: Bool) {
        isCameraRunning = active

        if active {
            cameraHysteresisTask?.cancel()
            cameraHysteresisTask = nil
            if inMeeting {
                trigger = .camera
            }
        } else if inMeeting {
            cameraHysteresisTask?.cancel()
            let hysteresis = timing.cameraHysteresisSeconds
            let sleep = sleep
            cameraHysteresisTask = Task { [weak self] in
                try? await sleep(.seconds(hysteresis))
                guard !Task.isCancelled else { return }
                await self?.evaluateCameraOff()
            }
        }
    }

    private func evaluateCameraOff() async {
        guard inMeeting else { return }
        if hasMeetingOnlySignal {
            await evaluateMeetingSignal()
            return
        }

        // If mic is still keeping a meeting app alive, downgrade trigger.
        if isMicRunning, micActiveAt != nil, detectedApp != nil {
            trigger = .micAndApp
            return
        }
        // Nothing sustains the detection any more.
        endDetection()
    }

    // MARK: - Mic handling

    private func handleMicSignal(_ active: Bool) async {
        isMicRunning = active

        if active {
            if micActiveAt == nil { micActiveAt = Date() }
            scheduleMicDebounce()
        } else {
            micActiveAt = nil
            pendingAudioCallBundleID = nil
            micDebounceTask?.cancel()
            micDebounceTask = nil
            if inMeeting, trigger == .micAndApp, !isCameraRunning, !hasMeetingOnlySignal {
                endDetection()
                return
            }
            // Mic releasing is a strong hint the meeting app has left the call.
            // Re-check immediately instead of waiting for the 3 s watchdog tick,
            // so auto-stop fires within a second of Zoom quitting the meeting.
            if inMeeting {
                await evaluateMeetingSignal()
            }
        }
    }

    private func scheduleMicDebounce() {
        pendingAudioCallBundleID = nil
        scheduleMicCheck(after: timing.debounceSeconds)
    }

    /// Run `evaluateMicAfterDebounce` after `delay`, replacing any pending check.
    /// Mic release cancels it.
    private func scheduleMicCheck(after delay: TimeInterval) {
        guard let activeSince = micActiveAt else { return }
        micDebounceTask?.cancel()
        let sleep = sleep
        micDebounceTask = Task { [weak self] in
            try? await sleep(.seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.evaluateMicAfterDebounce(activeSince: activeSince)
        }
    }

    private func evaluateMicAfterDebounce(activeSince: Date) async {
        // Mic went off during the sleep.
        guard let current = micActiveAt, current == activeSince else { return }
        // A previous debounce may already have started detection.
        guard !inMeeting else { return }
        // Mic alone never triggers; require a meeting app.
        let scan = await scanForMeetingApp()
        guard !Task.isCancelled, micActiveAt == activeSince, !inMeeting else { return }

        guard let detected = scan.detected else {
            pendingAudioCallBundleID = nil
            // An audio-gated app runs but is not in a call yet (Slack open, or
            // recording a clip). No event tells us when a call starts, so poll
            // while the mic stays on.
            if scan.waitingOnAudio { scheduleMicCheck(after: timing.endProcessPollSeconds) }
            return
        }
        if detected.endAudioPrefix != nil, pendingAudioCallBundleID != detected.app.bundleID {
            pendingAudioCallBundleID = detected.app.bundleID
            scheduleMicCheck(after: timing.debounceSeconds)
            return
        }
        pendingAudioCallBundleID = nil
        beginDetection(detected, trigger: .micAndApp)
    }

    // MARK: - Process lifecycle handling

    private func handleProcessEvent(_ event: ProcessLifecycleEvent) {
        switch event {
        case .launched(let bundleID):
            let isMeetingApp = prioritizedApps.contains { app in
                app.bundleID == bundleID || app.effectiveEndProcessBundleID == bundleID
            } || customBundleIDs.contains(bundleID)
            if !inMeeting, isMicRunning, isMeetingApp {
                scheduleMicDebounce()
            }
            // Watched process came back (e.g. user rejoined a Zoom meeting) while
            // a grace-period end was pending — cancel the pending end.
            guard bundleID == endProcessBundleID, endGraceTask != nil else { return }
            logger.info("end-process relaunched (\(bundleID, privacy: .public)) — cancelling grace")
            cancelEndGrace()

        case .terminated(let bundleID):
            guard inMeeting, bundleID == endProcessBundleID else { return }
            logger.info("end-process terminated (\(bundleID, privacy: .public)) — scheduling grace end")
            scheduleEndGrace()
        }
    }

    private func scheduleEndGrace() {
        let grace = timing.endGraceSeconds
        cancelEndGrace()
        let sleep = sleep
        endGraceTask = Task { [weak self] in
            try? await sleep(.seconds(grace))
            guard !Task.isCancelled else { return }
            await self?.evaluateEndGrace()
        }
    }

    private func cancelEndGrace() {
        endGraceTask?.cancel()
        endGraceTask = nil
    }

    private func evaluateEndGrace() async {
        // Call audio has no relaunch event, so check it again before the end:
        // a device switch can stop the audio for a moment.
        if inMeeting, let prefix = endAudioPrefix {
            let activity = await appAudioActivity(prefix: prefix)
            guard !Task.isCancelled else { return }
            // Only a successful read that shows no call audio may end the meeting.
            if activity?.sustainsCall ?? true, inMeeting, endAudioPrefix == prefix {
                logger.info("call audio resumed or unknown during grace — keeping meeting")
                endGraceTask = nil
                return
            }
        }
        endGraceTask = nil
        guard inMeeting else { return }
        endDetection()
    }

    // MARK: - Detection transitions

    private func beginDetection(_ detected: DetectedMeetingApp, trigger: MeetingDetectionTrigger) {
        inMeeting = true
        detectedApp = detected.app
        endProcessBundleID = detected.endProcessBundleID
        endAudioPrefix = detected.endAudioPrefix
        self.trigger = trigger
        cancelEndGrace()
        startEndProcessWatchdog()
        let summary = "trigger=\(trigger) app=\(detected.app.bundleID) "
            + "endProc=\(detected.endProcessBundleID) endAudio=\(detected.endAudioPrefix ?? "-")"
        logger.info("meeting detected \(summary, privacy: .public)")
    }

    private func endDetection() {
        logger.info("meeting ended")
        inMeeting = false
        detectedApp = nil
        endProcessBundleID = nil
        endAudioPrefix = nil
        trigger = nil
        cancelEndGrace()
        stopEndProcessWatchdog()
        // The mic can stay on after a meeting ends (our own recording, another
        // app). No new mic event will come, so scan again for the next meeting.
        if isMicRunning { scheduleMicDebounce() }
    }

    // MARK: - End-process watchdog

    /// Start periodic polling while a meeting is active. Triggers
    /// `scheduleEndGrace()` when the keyed `endProcessBundleID` is no longer in
    /// the running set — covers the case where NSWorkspace's terminate
    /// notification is dropped (observed for `us.zoom.CptHost`) — or when the
    /// app's call audio stops (`endAudioPrefix`).
    /// No-op when the current detection has no `endProcessBundleID`.
    private func startEndProcessWatchdog() {
        stopEndProcessWatchdog()
        guard endProcessBundleID != nil else { return }
        let interval = timing.endProcessPollSeconds
        let sleep = sleep
        endProcessPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await sleep(.seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.evaluateMeetingSignal()
            }
        }
    }

    private func stopEndProcessWatchdog() {
        endProcessPollTask?.cancel()
        endProcessPollTask = nil
    }

    private func evaluateMeetingSignal() async {
        guard inMeeting,
              let bundleID = endProcessBundleID,
              endGraceTask == nil
        else { return }
        let audioPrefix = endAudioPrefix
        let running = Set(await processSource.runningSnapshot().map(\.bundleID))
        var activity: AppAudioActivity?
        if let audioPrefix { activity = await appAudioActivity(prefix: audioPrefix) }
        guard !Task.isCancelled, inMeeting, endProcessBundleID == bundleID, endAudioPrefix == audioPrefix,
              endGraceTask == nil
        else { return }
        if !running.contains(bundleID) {
            logger.info(
                "end-process \(bundleID, privacy: .public) no longer running (watchdog) — scheduling grace end",
            )
            scheduleEndGrace()
        } else if audioPrefix != nil, activity?.sustainsCall == false {
            logger.info("call audio of \(bundleID, privacy: .public) stopped — scheduling grace end")
            scheduleEndGrace()
        }
    }

    /// `nil` when Core Audio could not be read; the caller must not treat that as idle.
    private func appAudioActivity(prefix: String) async -> AppAudioActivity? {
        guard let snapshot = await audioActivitySource.snapshot() else {
            logger.info("process audio state unknown — read failed")
            return nil
        }
        return AppAudioActivity.of(prefix: prefix, in: snapshot)
    }

    // MARK: - Process scan

    /// Bundle ID of Zoom's meeting-only helper process. Spawns when a meeting
    /// starts, disappears when it ends — a reliable "Zoom is in a meeting" signal.
    nonisolated static let zoomMeetingHelperBundleID = "us.zoom.CptHost"
    nonisolated static let zoomBundleID = "us.zoom.xos"

    nonisolated static let slackBundleID = "com.tinyspeck.slackmacgap"

    /// Result of `scanForMeetingApp` — pairs the user-facing `MeetingApp` with the
    /// signals that end the session.
    private struct DetectedMeetingApp {
        let app: MeetingApp
        let endProcessBundleID: String
        let endAudioPrefix: String?
    }

    private struct MeetingAppScan {
        let detected: DetectedMeetingApp?
        /// An audio-gated app runs, so a later check may still find a call.
        let waitingOnAudio: Bool
    }

    private func scanForMeetingApp() async -> MeetingAppScan {
        let snapshot = await processSource.runningSnapshot()
        let runningBundleIDs = Set(snapshot.map(\.bundleID))
        // Read per-process audio only when an audio-gated app runs.
        let audioGatedRunning = prioritizedApps.contains { entry in
            entry.audioProcessPrefix != nil && runningBundleIDs.contains(entry.bundleID)
        }
        // A failed read finds no call; the mic-on poll tries again.
        let audioActivity = audioGatedRunning ? await audioActivitySource.snapshot() ?? [] : []

        guard let entry = Self.selectMeetingApp(
            running: runningBundleIDs,
            prioritizedApps: prioritizedApps,
            customBundleIDs: customBundleIDs,
            audioActivity: audioActivity,
        ) else { return MeetingAppScan(detected: nil, waitingOnAudio: audioGatedRunning) }

        // Prefer the live localized name from the snapshot over the stored display
        // name, but fall back to it (and finally the bundle ID).
        let localizedName = snapshot.first { $0.bundleID == entry.bundleID }?.localizedName
        let app = MeetingApp(bundleID: entry.bundleID, name: localizedName ?? entry.displayName)
        let detected = DetectedMeetingApp(
            app: app,
            endProcessBundleID: entry.effectiveEndProcessBundleID,
            endAudioPrefix: entry.audioProcessPrefix,
        )
        return MeetingAppScan(detected: detected, waitingOnAudio: false)
    }

    /// Pure selection logic — picks the highest-priority meeting app from a set of
    /// running bundle IDs. Extracted from the `NSWorkspace` scan so it can be unit-tested.
    ///
    /// Rules:
    /// 1. Zoom (`us.zoom.xos`) is only considered when its in-meeting helper
    ///    (`us.zoom.CptHost`) is also running — this rules out the "Zoom launched
    ///    but idle" false positive while another app is actually in a call.
    /// 2. An app with an `audioProcessPrefix` (Slack) is only considered while its
    ///    processes record and play audio (`AppAudioActivity.startsCall`) — Slack
    ///    open, or recording a voice clip, is not a meeting.
    ///    While such an app records the mic without playing audio, no lower-priority
    ///    app is picked: the mic use is that app's, and its call may be starting.
    /// 3. `prioritizedApps` are scanned in array order — first match wins.
    /// 4. `customBundleIDs` are scanned last (lowest priority).
    static func selectMeetingApp(
        running: Set<String>,
        prioritizedApps: [MeetingAppEntry],
        customBundleIDs: [String],
        audioActivity: [ProcessAudioActivity] = [],
    ) -> MeetingAppEntry? {
        let zoomInMeeting = running.contains(zoomMeetingHelperBundleID)
        for entry in prioritizedApps where running.contains(entry.bundleID) {
            if let prefix = entry.audioProcessPrefix {
                let activity = AppAudioActivity.of(prefix: prefix, in: audioActivity)
                if activity.startsCall { return entry }
                // The app records the mic but plays nothing yet: a huddle that is
                // starting, or a clip. The mic is this app's, so an idle app that
                // is merely running must not claim the meeting.
                if activity == .inputOnly { return nil }
                continue
            }
            // Only pick Zoom when it is confirmed to be in a meeting.
            if entry.bundleID != zoomBundleID || zoomInMeeting { return entry }
        }

        if let custom = customBundleIDs.first(where: running.contains) {
            return MeetingAppEntry(bundleID: custom, displayName: custom)
        }
        return nil
    }

    // MARK: - Known meeting apps

    /// Bundle IDs + display names for the apps we treat as meeting-capable.
    /// Listed in **priority order** — when multiple apps are running simultaneously,
    /// earlier entries win. Zoom / Slack / Teams are prioritized over chat apps
    /// that merely happen to also support calls (Discord, WhatsApp).
    nonisolated static let defaultMeetingApps: [MeetingAppEntry] = [
        MeetingAppEntry(
            bundleID: "us.zoom.xos",
            displayName: "Zoom",
            endProcessBundleID: zoomMeetingHelperBundleID,
        ),
        // Slack runs all day, so only a huddle counts: a Slack process (the app or
        // its Electron helper, `com.tinyspeck.slackmacgap.helper`) must record and
        // play audio. The huddle ends when that audio stops, while Slack keeps running.
        MeetingAppEntry(bundleID: slackBundleID, displayName: "Slack", audioProcessPrefix: slackBundleID),
        MeetingAppEntry(bundleID: "com.microsoft.teams2", displayName: "Microsoft Teams"),
        MeetingAppEntry(bundleID: "com.microsoft.teams", displayName: "Microsoft Teams (classic)"),
        MeetingAppEntry(bundleID: "com.apple.FaceTime", displayName: "FaceTime"),
        MeetingAppEntry(bundleID: "com.cisco.webexmeetingsapp", displayName: "Webex"),
        MeetingAppEntry(
            bundleID: "com.google.Chrome.app.kjgfgldnnfobanmcafgkdilakhehfkbm",
            displayName: "Google Meet (PWA)",
        ),
        MeetingAppEntry(bundleID: "app.tuple.app", displayName: "Tuple"),
        MeetingAppEntry(bundleID: "co.around.Around", displayName: "Around"),
        MeetingAppEntry(bundleID: "net.whatsapp.WhatsApp", displayName: "WhatsApp"),
        MeetingAppEntry(bundleID: "com.hnc.Discord", displayName: "Discord"),
    ]
}

// MARK: - Timing

extension MeetingDetector {
    /// Waits for a delay; throws when the task is cancelled. The app uses
    /// `Task.sleep`. Tests pass a clock they move by hand, so no test waits
    /// for real time. Main actor, so a test clock runs on the detector's actor.
    typealias Sleep = @MainActor (Duration) async throws -> Void

    /// Delays the detector waits for. Injected so tests can run in fractions of a second.
    struct Timing: Sendable {
        /// Mic must stay on this long before a meeting starts. An audio-gated app
        /// (Slack) must also show call audio on two checks this far apart.
        var debounceSeconds: TimeInterval
        var cameraHysteresisSeconds: TimeInterval
        /// The end signal must hold this long before the meeting ends.
        var endGraceSeconds: TimeInterval
        /// Interval of the end watchdog, and of the call-audio checks while the
        /// mic is on and an audio-gated app is not in a call yet.
        var endProcessPollSeconds: TimeInterval

        static let standard = Self(
            debounceSeconds: 5,
            cameraHysteresisSeconds: 3,
            endGraceSeconds: 3,
            endProcessPollSeconds: 3,
        )
    }
}
