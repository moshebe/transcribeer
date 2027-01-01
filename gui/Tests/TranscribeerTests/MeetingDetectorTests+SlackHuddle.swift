import Foundation
import Testing
@testable import TranscribeerApp

// MARK: - Mock Audio Activity Source

/// Scripted per-process audio state, read by the detector on every check.
final class MockProcessAudioActivitySource: ProcessAudioActivitySource, @unchecked Sendable {
    private let lock = NSLock()
    private var activity: [ProcessAudioActivity]? = []

    /// Main actor, like the detector, for the fixed order `TestClock` needs.
    @MainActor
    func snapshot() async -> [ProcessAudioActivity]? {
        lock.withLock { activity }
    }

    /// `nil` models a failed Core Audio read.
    func set(_ activity: [ProcessAudioActivity]?) {
        lock.withLock { self.activity = activity }
    }
}

// MARK: - Fixtures

private enum SlackAudio {
    static let app = MeetingDetector.slackBundleID
    static let helper = "com.tinyspeck.slackmacgap.helper"

    static func process(_ bundleID: String, input: Bool, output: Bool) -> ProcessAudioActivity {
        ProcessAudioActivity(bundleID: bundleID, isRunningInput: input, isRunningOutput: output)
    }

    /// A huddle as Electron runs it: the helper records and plays audio.
    static let huddle = [process(helper, input: true, output: true)]
}

/// Longer than debounce + confirmation (5 s + 5 s), and than a watchdog
/// tick + grace (3 s + 3 s). Time is on `TestClock`, so it costs nothing.
private let settle = Duration.seconds(20)

// MARK: - Slack huddle tests

extension MeetingDetectorTests {
    @MainActor
    private struct SlackRig {
        let mic = MockSignalSource()
        let process = MockProcessLifecycleSource()
        let audio = MockProcessAudioActivitySource()
        let clock: TestClock
        let detector: MeetingDetector

        init(clock: TestClock, alsoRunning: [String] = []) {
            self.clock = clock
            process.setRunning(
                [RunningAppSnapshot(bundleID: SlackAudio.app, localizedName: "Slack")]
                    + alsoRunning.map { RunningAppSnapshot(bundleID: $0, localizedName: nil) },
            )
            detector = MeetingDetector(
                audioSource: mic,
                cameraSource: MockSignalSource(),
                processSource: process,
                audioActivitySource: audio,
                sleep: clock.sleep,
            )
        }

        /// Start a huddle and wait until the detector reports it.
        func startHuddle() async {
            audio.set(SlackAudio.huddle)
            detector.start()
            mic.emit(true)
            // Debounce, then a second check 5 s later confirms the call audio.
            await clock.advance(by: .seconds(10))
        }
    }

    struct SlackStartCase: CustomTestStringConvertible, Sendable {
        let name: String
        let audio: [ProcessAudioActivity]
        let detects: Bool
        var testDescription: String { name }
    }

    @Test("Slack huddle start", arguments: [
        SlackStartCase(name: "Slack only runs", audio: [], detects: false),
        SlackStartCase(
            name: "voice clip records the mic but plays nothing",
            audio: [SlackAudio.process(SlackAudio.helper, input: true, output: false)],
            detects: false,
        ),
        SlackStartCase(
            name: "Slack plays a sound, another app records",
            audio: [
                SlackAudio.process(SlackAudio.helper, input: false, output: true),
                SlackAudio.process("com.apple.VoiceMemos", input: true, output: false),
            ],
            detects: false,
        ),
        SlackStartCase(
            name: "call audio of a lookalike bundle ID",
            audio: [SlackAudio.process("com.tinyspeck.slackmacgapx", input: true, output: true)],
            detects: false,
        ),
        SlackStartCase(name: "huddle in the Electron helper", audio: SlackAudio.huddle, detects: true),
        SlackStartCase(
            name: "huddle split over app and helper",
            audio: [
                SlackAudio.process(SlackAudio.app, input: true, output: false),
                SlackAudio.process(SlackAudio.helper, input: false, output: true),
            ],
            detects: true,
        ),
    ])
    func slackHuddleStart(_ testCase: SlackStartCase) async {
        let rig = SlackRig(clock: clock)
        rig.audio.set(testCase.audio)
        rig.detector.start()
        defer { rig.detector.stop() }

        rig.mic.emit(true)
        await clock.advance(by: .seconds(5))
        #expect(!rig.detector.inMeeting, "one check of call audio is not enough")
        await clock.advance(by: settle)

        #expect(rig.detector.inMeeting == testCase.detects)
        #expect(rig.detector.detectedApp?.bundleID == (testCase.detects ? SlackAudio.app : nil))
    }

    @Test("a voice clip that turns into a huddle is detected once the call audio starts")
    func slackClipThenHuddle() async {
        let rig = SlackRig(clock: clock)
        rig.audio.set([SlackAudio.process(SlackAudio.helper, input: true, output: false)])
        rig.detector.start()
        defer { rig.detector.stop() }

        rig.mic.emit(true)
        await clock.advance(by: settle)
        #expect(!rig.detector.inMeeting)

        rig.audio.set(SlackAudio.huddle)
        await clock.advance(by: settle)
        #expect(rig.detector.inMeeting)
    }

    struct SlackEndCase: CustomTestStringConvertible, Sendable {
        let name: String
        let audioAfter: [ProcessAudioActivity]
        /// The system mic stays on, as it does while Transcribeer records.
        let micStaysOn: Bool
        let slackQuits: Bool
        let stillInMeeting: Bool
        var testDescription: String { name }
    }

    @Test("Slack huddle end", arguments: [
        SlackEndCase(
            name: "huddle ends while Slack and our recording keep running",
            audioAfter: [],
            micStaysOn: true,
            slackQuits: false,
            stillInMeeting: false,
        ),
        SlackEndCase(
            name: "huddle ends and the mic goes off",
            audioAfter: [],
            micStaysOn: false,
            slackQuits: false,
            stillInMeeting: false,
        ),
        SlackEndCase(
            name: "Slack quits",
            audioAfter: [],
            micStaysOn: true,
            slackQuits: true,
            stillInMeeting: false,
        ),
        SlackEndCase(
            name: "user mutes: the other side still plays",
            audioAfter: [SlackAudio.process(SlackAudio.helper, input: false, output: true)],
            micStaysOn: false,
            slackQuits: false,
            stillInMeeting: true,
        ),
        SlackEndCase(
            name: "huddle goes on",
            audioAfter: SlackAudio.huddle,
            micStaysOn: true,
            slackQuits: false,
            stillInMeeting: true,
        ),
    ])
    func slackHuddleEnd(_ testCase: SlackEndCase) async {
        let rig = SlackRig(clock: clock)
        await rig.startHuddle()
        defer { rig.detector.stop() }
        #expect(rig.detector.inMeeting)

        rig.audio.set(testCase.audioAfter)
        if !testCase.micStaysOn { rig.mic.emit(false) }
        if testCase.slackQuits { rig.process.terminate(bundleID: SlackAudio.app) }
        await clock.advance(by: settle)

        #expect(rig.detector.inMeeting == testCase.stillInMeeting)
    }

    @Test("call audio back within the grace period keeps the huddle (device switch)")
    func slackAudioGapWithinGrace() async {
        let rig = SlackRig(clock: clock)
        await rig.startHuddle()
        defer { rig.detector.stop() }

        // The watchdog tick 3 s after detection sees no call audio and
        // starts the 3 s grace. The audio is back 1 s into the grace.
        rig.audio.set([])
        await clock.advance(by: .seconds(4))
        #expect(rig.detector.inMeeting)
        rig.audio.set(SlackAudio.huddle)
        await clock.advance(by: settle)

        #expect(rig.detector.inMeeting)
    }

    @Test("a second huddle is detected while the mic stays on between huddles")
    func slackSecondHuddleUnderContinuousMic() async {
        let rig = SlackRig(clock: clock)
        await rig.startHuddle()
        defer { rig.detector.stop() }
        #expect(rig.detector.inMeeting)

        rig.audio.set([])
        await clock.advance(by: settle)
        #expect(!rig.detector.inMeeting)

        rig.audio.set(SlackAudio.huddle)
        await clock.advance(by: settle)
        #expect(rig.detector.inMeeting, "No new mic event comes; the end must re-arm the scan")
    }

    @Test("a failed audio read never ends the huddle; a read that shows no audio does")
    func slackUnknownAudioKeepsHuddle() async {
        let rig = SlackRig(clock: clock)
        await rig.startHuddle()
        defer { rig.detector.stop() }

        rig.audio.set(nil)
        await clock.advance(by: settle)
        #expect(rig.detector.inMeeting)

        rig.audio.set([])
        await clock.advance(by: settle)
        #expect(!rig.detector.inMeeting)
    }

    @Test("an idle Teams does not claim the mic while a Slack huddle is starting")
    func slackStartingHuddleBeatsIdleTeams() async {
        let rig = SlackRig(clock: clock, alsoRunning: ["com.microsoft.teams2"])
        rig.audio.set([SlackAudio.process(SlackAudio.helper, input: true, output: false)])
        rig.detector.start()
        defer { rig.detector.stop() }

        rig.mic.emit(true)
        await clock.advance(by: settle)
        #expect(!rig.detector.inMeeting)

        rig.audio.set(SlackAudio.huddle)
        await clock.advance(by: settle)
        #expect(rig.detector.detectedApp?.bundleID == SlackAudio.app)
    }

    // MARK: - Pure rules

    @Test("Slack recording the mic without a call blocks lower-priority apps", arguments: [
        (false, false, "com.microsoft.teams2"),
        (true, false, nil),
        (true, true, MeetingDetector.slackBundleID),
    ] as [(Bool, Bool, String?)])
    func slackInputBlocksIdleApps(input: Bool, output: Bool, expected: String?) {
        let selected = MeetingDetector.selectMeetingApp(
            running: [MeetingDetector.slackBundleID, "com.microsoft.teams2"],
            prioritizedApps: MeetingDetector.defaultMeetingApps,
            customBundleIDs: [],
            audioActivity: [SlackAudio.process(SlackAudio.helper, input: input, output: output)],
        )
        #expect(selected?.bundleID == expected)
    }

    @Test("app audio activity merges the app's own processes only", arguments: [
        ([SlackAudio.process(SlackAudio.helper, input: true, output: true)], AppAudioActivity.inputAndOutput),
        ([SlackAudio.process(SlackAudio.app, input: true, output: false)], .inputOnly),
        ([SlackAudio.process(SlackAudio.helper, input: false, output: true)], .outputOnly),
        ([SlackAudio.process("com.tinyspeck.slackmacgapx", input: true, output: true)], .idle),
        ([SlackAudio.process("us.zoom.xos", input: true, output: true)], .idle),
        ([], .idle),
    ])
    func appAudioActivity(processes: [ProcessAudioActivity], expected: AppAudioActivity) {
        #expect(AppAudioActivity.of(prefix: SlackAudio.app, in: processes) == expected)
    }

    @Test("Slack huddle title from window titles", arguments: [
        (["Huddle: #design - Acme - Slack"], "Huddle: #design"),
        (["general (Channel) - Acme - Slack", "Huddle with Dana - Acme - Slack"], "Huddle with Dana"),
        (["Huddles - Acme - Slack"], nil),
        (["Huddle - Acme - Slack"], nil),
        (["general (Channel) - Acme - Slack"], nil),
        ([], nil),
    ] as [([String], String?)])
    func slackHuddleTitle(windowTitles: [String], expected: String?) {
        #expect(SlackHuddleTitleReader.huddleTitle(fromWindowTitles: windowTitles) == expected)
    }

    @Test("stored auto-record bundle IDs migrate the old Slack ID", arguments: [
        ("com.slack.Slack", MeetingDetector.slackBundleID),
        (MeetingDetector.slackBundleID, MeetingDetector.slackBundleID),
        ("us.zoom.xos", "us.zoom.xos"),
    ])
    func migratesSlackBundleID(stored: String, expected: String) {
        #expect(ConfigManager.migratedMeetingAppBundleID(stored) == expected)
    }
}
