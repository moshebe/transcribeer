import Foundation
import Testing
@testable import TranscribeerApp

// MARK: - Mock Signal Sources

/// Replays a scripted sequence of process lifecycle events to the detector.
/// Also acts as the running-apps snapshot source — pre-seed `setRunning(_:)`
/// before starting detection to make `scanForMeetingApp` deterministic.
final class MockProcessLifecycleSource: ProcessLifecycleSource, @unchecked Sendable {
    let events: AsyncStream<ProcessLifecycleEvent>
    private let continuation: AsyncStream<ProcessLifecycleEvent>.Continuation
    private let lock = NSLock()
    private var running: [RunningAppSnapshot] = []

    init() {
        let (stream, capturedContinuation) = AsyncStream.makeStream(of: ProcessLifecycleEvent.self)
        self.events = stream
        self.continuation = capturedContinuation
    }

    /// Main actor, like the detector: the call does not leave the main
    /// actor, so `TestClock` keeps a fixed order of work.
    @MainActor
    func runningSnapshot() async -> [RunningAppSnapshot] {
        lock.withLock { running }
    }

    /// Replace the set of "currently running" apps used by `runningSnapshot()`.
    func setRunning(_ apps: [RunningAppSnapshot]) {
        lock.lock()
        running = apps
        lock.unlock()
    }

    /// Emit a termination event and remove the app from the running snapshot.
    func terminate(bundleID: String) {
        lock.lock()
        running.removeAll { $0.bundleID == bundleID }
        lock.unlock()
        continuation.yield(.terminated(bundleID: bundleID))
    }

    /// Emit a launch event and add the app to the running snapshot.
    func launch(bundleID: String, localizedName: String? = nil) {
        lock.lock()
        if !running.contains(where: { $0.bundleID == bundleID }) {
            running.append(RunningAppSnapshot(bundleID: bundleID, localizedName: localizedName))
        }
        lock.unlock()
        continuation.yield(.launched(bundleID: bundleID))
    }

    func emit(_ event: ProcessLifecycleEvent) {
        continuation.yield(event)
    }

    func finish() {
        continuation.finish()
    }
}

/// Replays a scripted sequence of signal values to the detector's AsyncStream.
final class MockSignalSource: AudioSignalSource, CameraSignalSource, @unchecked Sendable {
    let signals: AsyncStream<Bool>
    private let continuation: AsyncStream<Bool>.Continuation
    private var currentValue = false
    private let lock = NSLock()

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return currentValue
    }

    init() {
        let (stream, capturedContinuation) = AsyncStream.makeStream(of: Bool.self)
        self.signals = stream
        self.continuation = capturedContinuation
    }

    func emit(_ value: Bool) {
        lock.lock()
        currentValue = value
        lock.unlock()
        continuation.yield(value)
    }

    func finish() {
        continuation.finish()
    }
}

// MARK: - Tests

@MainActor
struct MeetingDetectorTests {
    /// The detector waits on this clock, with the production delays
    /// (`Timing.standard`): 5 s debounce, 3 s camera hysteresis, 3 s grace,
    /// 3 s watchdog. The tests move it by hand, so they take no real time.
    let clock = TestClock()

    func makeDetector(
        audio: MockSignalSource,
        camera: MockSignalSource = MockSignalSource(),
        process: MockProcessLifecycleSource = MockProcessLifecycleSource(),
        audioActivity: MockProcessAudioActivitySource = MockProcessAudioActivitySource(),
        apps: [MeetingAppEntry] = MeetingDetector.defaultMeetingApps,
    ) -> MeetingDetector {
        MeetingDetector(
            audioSource: audio,
            cameraSource: camera,
            processSource: process,
            audioActivitySource: audioActivity,
            apps: apps,
            sleep: clock.sleep,
        )
    }

    private static let zoomInMeeting = [
        RunningAppSnapshot(bundleID: "us.zoom.xos", localizedName: "Zoom"),
        RunningAppSnapshot(bundleID: "us.zoom.CptHost", localizedName: nil),
    ]

    private static let zoomOnly: [MeetingAppEntry] = [
        MeetingAppEntry(bundleID: "us.zoom.xos", displayName: "Zoom", endProcessBundleID: "us.zoom.CptHost"),
    ]

    @Test("camera alone cannot start detection", arguments: [false, true])
    func cameraAloneDoesNotStartDetection(meetingAppRunning: Bool) async {
        let audio = MockSignalSource()
        let camera = MockSignalSource()
        let process = MockProcessLifecycleSource()
        if meetingAppRunning { process.setRunning(Self.zoomInMeeting) }
        let detector = makeDetector(audio: audio, camera: camera, process: process)
        camera.emit(true)
        detector.start()
        defer { detector.stop() }

        camera.emit(true)
        await clock.advance(by: .seconds(10))

        #expect(detector.inMeeting == false)
        #expect(detector.trigger == nil)
    }

    @Test("camera changes do not end an active Zoom call")
    func cameraOffKeepsZoomDetection() async {
        let audio = MockSignalSource()
        let camera = MockSignalSource()
        let process = MockProcessLifecycleSource()
        process.setRunning(Self.zoomInMeeting)
        let detector = makeDetector(audio: audio, camera: camera, process: process)
        detector.start()
        defer { detector.stop() }

        audio.emit(true)
        camera.emit(true)
        await clock.advance(by: .seconds(5))
        #expect(detector.inMeeting)

        camera.emit(false)
        audio.emit(false)
        // Past the 3 s hysteresis and the 3 s grace.
        await clock.advance(by: .seconds(10))

        #expect(detector.inMeeting)
    }

    @Test("mic alone never triggers detection without a meeting app running")
    func micAloneDoesNotTrigger() async {
        let audio = MockSignalSource()
        // Empty app list → no process scan can ever match.
        let detector = makeDetector(audio: audio, apps: [])
        detector.start()
        defer { detector.stop() }

        audio.emit(true)
        await clock.advance(by: .seconds(60))

        #expect(!detector.inMeeting)
    }

    @Test("mic off during debounce cancels pending detection; a sustained mic waits the full debounce")
    func micOffDuringDebounceCancels() async {
        let audio = MockSignalSource()
        let process = MockProcessLifecycleSource()
        process.setRunning(Self.zoomInMeeting)
        let detector = makeDetector(audio: audio, process: process)
        detector.start()
        defer { detector.stop() }

        audio.emit(true)
        await clock.advance(by: .seconds(1))
        audio.emit(false)
        await clock.advance(by: .seconds(10))
        #expect(!detector.inMeeting)

        audio.emit(true)
        await clock.advance(by: .milliseconds(4_900))
        #expect(!detector.inMeeting, "detected before the 5 s debounce")
        await clock.advance(by: .milliseconds(100))
        #expect(detector.inMeeting, "The same fixture must detect a sustained microphone signal")
    }

    @Test("Zoom joining a call is detected when the microphone was already active")
    func meetingHelperLaunchRechecksActiveMic() async {
        let audio = MockSignalSource()
        let process = MockProcessLifecycleSource()
        process.setRunning([RunningAppSnapshot(bundleID: "us.zoom.xos", localizedName: "Zoom")])
        let detector = makeDetector(audio: audio, process: process)
        detector.start()
        defer { detector.stop() }

        audio.emit(true)
        await clock.advance(by: .seconds(6))
        #expect(detector.inMeeting == false)

        process.launch(bundleID: "us.zoom.CptHost")
        await clock.advance(by: .seconds(5))

        #expect(detector.inMeeting)
        #expect(detector.trigger == .micAndApp)
    }

    // MARK: - selectMeetingApp priority logic

    @Test("Zoom with its meeting helper wins over Discord")
    func zoomMeetingBeatsDiscord() {
        let running: Set<String> = ["us.zoom.xos", MeetingDetector.zoomMeetingHelperBundleID, "com.hnc.Discord"]
        let selected = MeetingDetector.selectMeetingApp(
            running: running,
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: [],
        )
        #expect(selected?.bundleID == "us.zoom.xos")
    }

    @Test("Zoom idle (no CptHost) is skipped — Discord wins when it's the only meeting app")
    func zoomIdleSkipped() {
        let running: Set<String> = ["us.zoom.xos", "com.hnc.Discord"]
        let selected = MeetingDetector.selectMeetingApp(
            running: running,
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: [],
        )
        #expect(selected?.bundleID == "com.hnc.Discord")
    }

    @Test("Slack in a huddle beats Teams; Slack only open lets Teams win", arguments: [true, false])
    func slackHuddleBeatsTeams(inHuddle: Bool) {
        let running: Set<String> = [MeetingDetector.slackBundleID, "com.microsoft.teams2"]
        let audio = inHuddle
            ? [
                ProcessAudioActivity(
                    bundleID: "com.tinyspeck.slackmacgap.helper",
                    isRunningInput: true,
                    isRunningOutput: true,
                ),
            ]
            : []
        let selected = MeetingDetector.selectMeetingApp(
            running: running,
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: [],
            audioActivity: audio,
        )
        #expect(selected?.bundleID == (inHuddle ? MeetingDetector.slackBundleID : "com.microsoft.teams2"))
    }

    @Test("Teams beats Discord when both are running")
    func teamsBeatsDiscord() {
        let running: Set<String> = ["com.microsoft.teams2", "com.hnc.Discord"]
        let selected = MeetingDetector.selectMeetingApp(
            running: running,
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: [],
        )
        #expect(selected?.bundleID == "com.microsoft.teams2")
    }

    @Test("Custom bundle IDs are last-resort when no known app is running")
    func customBundleFallback() {
        let running: Set<String> = ["com.example.custom-meeting-app"]
        let selected = MeetingDetector.selectMeetingApp(
            running: running,
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: ["com.example.custom-meeting-app"],
        )
        #expect(selected?.bundleID == "com.example.custom-meeting-app")
    }

    @Test("Known app beats custom bundle ID even at lower priority")
    func knownBeatsCustom() {
        let running: Set<String> = ["com.hnc.Discord", "com.example.custom"]
        let selected = MeetingDetector.selectMeetingApp(
            running: running,
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: ["com.example.custom"],
        )
        #expect(selected?.bundleID == "com.hnc.Discord")
    }

    @Test("No running app matches → returns nil")
    func noMatch() {
        let selected = MeetingDetector.selectMeetingApp(
            running: ["com.apple.Safari", "com.apple.Finder"],
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: [],
        )
        #expect(selected == nil)
    }

    @Test("stop() clears an established meeting")
    func stopClearsState() async {
        let (detector, _, _) = await startMicDetection(bundleID: "us.zoom.xos", endProcess: "us.zoom.CptHost")
        #expect(detector.inMeeting)

        detector.stop()
        #expect(!detector.inMeeting)
        #expect(detector.detectedApp == nil)
        #expect(detector.trigger == nil)
    }

    // MARK: - Process-lifecycle end detection

    /// Boots a detector with a single known app, pre-seeds the running-snapshot,
    /// and moves the clock past the microphone debounce.
    private func startMicDetection(
        bundleID: String,
        endProcess: String,
    ) async -> (MeetingDetector, MockProcessLifecycleSource, MockSignalSource) {
        let audio = MockSignalSource()
        let process = MockProcessLifecycleSource()
        process.setRunning([
            RunningAppSnapshot(bundleID: bundleID, localizedName: "Test App"),
            // Zoom only counts as in-meeting when CptHost is also running.
            RunningAppSnapshot(bundleID: endProcess, localizedName: nil),
        ])
        let apps = [
            MeetingAppEntry(bundleID: bundleID, displayName: "Test App", endProcessBundleID: endProcess),
        ]
        let detector = makeDetector(audio: audio, process: process, apps: apps)
        detector.start()
        audio.emit(true)
        await clock.advance(by: .seconds(5))
        return (detector, process, audio)
    }

    @Test("Zoom CptHost termination ends detection after the grace period")
    func cptHostTerminationEndsDetection() async {
        let (detector, process, _) = await startMicDetection(
            bundleID: "us.zoom.xos",
            endProcess: "us.zoom.CptHost",
        )
        defer { detector.stop() }
        #expect(detector.inMeeting)
        #expect(detector.detectedApp?.bundleID == "us.zoom.xos")

        process.terminate(bundleID: "us.zoom.CptHost")
        await clock.advance(by: .milliseconds(2_900))
        #expect(detector.inMeeting, "ended before the 3 s grace")

        await clock.advance(by: .milliseconds(200))
        #expect(!detector.inMeeting)
        #expect(detector.detectedApp == nil)
        #expect(detector.trigger == nil)
    }

    @Test("Non-Zoom app termination ends detection (falls back to main bundle)")
    func mainAppTerminationEndsDetection() async {
        let (detector, process, _) = await startMicDetection(
            bundleID: "com.microsoft.teams2",
            endProcess: "com.microsoft.teams2",
        )
        defer { detector.stop() }
        #expect(detector.inMeeting)

        process.terminate(bundleID: "com.microsoft.teams2")
        await clock.advance(by: .seconds(4))

        #expect(!detector.inMeeting)
    }

    @Test("Unrelated app termination does not end detection")
    func unrelatedTerminationIgnored() async {
        let (detector, process, _) = await startMicDetection(
            bundleID: "us.zoom.xos",
            endProcess: "us.zoom.CptHost",
        )
        defer { detector.stop() }
        #expect(detector.inMeeting)

        process.terminate(bundleID: "com.apple.Safari")
        await clock.advance(by: .seconds(30))

        #expect(detector.inMeeting)
    }

    @Test("End-process silently disappearing is caught by the watchdog")
    func silentEndProcessDisappearsEndsDetection() async {
        let (detector, process, _) = await startMicDetection(
            bundleID: "us.zoom.xos",
            endProcess: "us.zoom.CptHost",
        )
        defer { detector.stop() }
        #expect(detector.inMeeting)

        // Simulate the notification being dropped: remove from runningSnapshot
        // without firing a `.terminated` event.
        process.setRunning([
            RunningAppSnapshot(bundleID: "us.zoom.xos", localizedName: "Zoom"),
        ])

        // The watchdog ticks 3 s after detection, then the 3 s grace runs.
        await clock.advance(by: .milliseconds(5_900))
        #expect(detector.inMeeting, "ended before the watchdog tick and the grace")

        await clock.advance(by: .milliseconds(200))
        #expect(!detector.inMeeting)
        #expect(detector.detectedApp == nil)
    }

    @Test("Mic off + end-process gone ends detection without waiting for watchdog tick")
    func micOffWithGoneEndProcessEndsQuickly() async {
        let audio = MockSignalSource()
        let process = MockProcessLifecycleSource()
        process.setRunning(Self.zoomInMeeting)
        let detector = makeDetector(audio: audio, process: process, apps: Self.zoomOnly)
        detector.start()
        defer { detector.stop() }

        audio.emit(true)
        await clock.advance(by: .seconds(5))
        #expect(detector.inMeeting)

        // Zoom call ends: CptHost quits and mic is released. NSWorkspace's
        // terminate notification is intentionally NOT fired to model the
        // observed production bug.
        process.setRunning([
            RunningAppSnapshot(bundleID: "us.zoom.xos", localizedName: "Zoom"),
        ])
        audio.emit(false)

        // Only the 3 s grace: the watchdog path would need 6 s.
        await clock.advance(by: .milliseconds(3_100))

        #expect(!detector.inMeeting)
    }

    @Test("Mic off while end-process still running keeps detection (mute/unmute flow)")
    func micOffWithRunningEndProcessStaysInMeeting() async {
        let audio = MockSignalSource()
        let process = MockProcessLifecycleSource()
        process.setRunning(Self.zoomInMeeting)
        let detector = makeDetector(audio: audio, process: process, apps: Self.zoomOnly)
        detector.start()
        defer { detector.stop() }

        audio.emit(true)
        await clock.advance(by: .seconds(5))
        #expect(detector.inMeeting)

        // User mutes: mic goes silent but the call is still active.
        audio.emit(false)
        await clock.advance(by: .seconds(30))

        #expect(detector.inMeeting)
    }

    @Test("End-process relaunch during grace cancels the pending end")
    func relaunchDuringGraceCancelsEnd() async {
        let (detector, process, _) = await startMicDetection(
            bundleID: "us.zoom.xos",
            endProcess: "us.zoom.CptHost",
        )
        defer { detector.stop() }
        #expect(detector.inMeeting)

        process.terminate(bundleID: "us.zoom.CptHost")
        await clock.advance(by: .seconds(1))
        process.launch(bundleID: "us.zoom.CptHost")
        // Past the original 3 s grace and several watchdog ticks.
        await clock.advance(by: .seconds(30))

        #expect(detector.inMeeting)
    }
}
