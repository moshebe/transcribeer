import CaptureCore
import Foundation
import Testing
import UserNotifications
@testable import TranscribeerApp

// MARK: - Rule

struct SilentAudioRuleTests {
    private let rule = SilentAudioRule()

    @Test("A stream that has not started is never silent")
    func unarmedIsNeverSilent() {
        #expect(!rule.isMicrophoneSilent(SignalActivity(), now: 1_000))
        #expect(!rule.isSystemAudioSilent(SignalActivity(), now: 1_000, meetingSince: 0))
    }

    @Test("Mic: silent after 10 s with no non-zero sample", arguments: [
        (9.9, false),
        (10.0, true),
        (60.0, true),
    ])
    func micThreshold(elapsed: Double, expected: Bool) {
        let zerosOnly = SignalActivity(armedAt: 100, lastBufferAt: 100 + elapsed)
        #expect(rule.isMicrophoneSilent(zerosOnly, now: 100 + elapsed) == expected)
    }

    @Test("Mic: a stalled stream counts as silent too")
    func micStall() {
        let stalled = SignalActivity(armedAt: 0, lastBufferAt: 1, lastSignalAt: 1)
        #expect(rule.isMicrophoneSilent(stalled, now: 11))
    }

    @Test("Mic: recent signal keeps it live, however quiet")
    func micLive() {
        let live = SignalActivity(armedAt: 0, lastBufferAt: 600, lastSignalAt: 599)
        #expect(!rule.isMicrophoneSilent(live, now: 600))
    }

    @Test("System: zeros with no meeting never warn, however long")
    func systemZerosWithoutMeeting() {
        let zeros = SignalActivity(armedAt: 0, lastBufferAt: 3_600, generationStartedAt: 0)
        #expect(!rule.isSystemAudioSilent(zeros, now: 3_600, meetingSince: nil))
    }

    @Test("System: a meeting with no sound since capture start warns after 120 s")
    func systemZerosInMeeting() {
        let zeros = SignalActivity(armedAt: 0, lastBufferAt: 119, generationStartedAt: 0)
        #expect(!rule.isSystemAudioSilent(zeros, now: 119, meetingSince: 0))
        #expect(rule.isSystemAudioSilent(zeros, now: 120, meetingSince: 0))
    }

    /// The recording started before the call. Count from the call, or the
    /// warning would fire the moment the call is detected.
    @Test("System: silence counts from the meeting start, not the recording start")
    func systemCountsFromMeeting() {
        let zeros = SignalActivity(armedAt: 0, lastBufferAt: 600, generationStartedAt: 0)
        #expect(!rule.isSystemAudioSilent(zeros, now: 600, meetingSince: 500))
        #expect(rule.isSystemAudioSilent(zeros, now: 620, meetingSince: 500))
    }

    /// Once the other side was heard, a long pause is most likely a quiet call.
    @Test("System: after any sound in this capture, silence does not warn")
    func systemHeardOnce() {
        let heard = SignalActivity(
            armedAt: 0,
            lastBufferAt: 3_600,
            lastSignalAt: 5,
            generationStartedAt: 0
        )
        #expect(!rule.isSystemAudioSilent(heard, now: 3_600, meetingSince: 0))
    }

    /// Music before the call proves nothing about the call.
    @Test("System: sound from before the meeting does not hide a silent call")
    func systemSoundBeforeMeeting() {
        let musicThenZeros = SignalActivity(
            armedAt: 0,
            lastBufferAt: 419,
            lastSignalAt: 250,
            generationStartedAt: 0
        )
        #expect(!rule.isSystemAudioSilent(musicThenZeros, now: 419, meetingSince: 300))
        #expect(rule.isSystemAudioSilent(musicThenZeros, now: 420, meetingSince: 300))
    }

    /// A route change rebuilds the tap, and the new route can fail alone.
    @Test("System: a rebuilt capture with no sound counts from the rebuild")
    func systemRebuild() {
        let rebuilt = SignalActivity(
            armedAt: 0,
            lastBufferAt: 400,
            lastSignalAt: 250,
            generationStartedAt: 300
        )
        #expect(!rule.isSystemAudioSilent(rebuilt, now: 400, meetingSince: 0))
        #expect(rule.isSystemAudioSilent(rebuilt, now: 420, meetingSince: 0))
    }

    @Test("System: no buffers for 15 s warns even without a meeting", arguments: [
        (14.9, false),
        (15.0, true),
    ])
    func systemStall(gap: Double, expected: Bool) {
        let stalled = SignalActivity(
            armedAt: 0,
            lastBufferAt: 100,
            lastSignalAt: 100,
            generationStartedAt: 0
        )
        #expect(rule.isSystemAudioSilent(stalled, now: 100 + gap, meetingSince: nil) == expected)
    }

    @Test("System: a tap that never delivers a buffer warns after 15 s")
    func systemNeverStarted() {
        #expect(rule.isSystemAudioSilent(SignalActivity(armedAt: 0), now: 15, meetingSince: nil))
    }
}

// MARK: - Episodes

struct SilenceEpisodesTests {
    @Test("Each silent stretch gives one began and one ended")
    func edges() {
        var episodes = SilenceEpisodes()
        #expect(episodes.update([]).isEmpty)
        #expect(episodes.update([.microphone]) == [.began(.microphone)])
        #expect(episodes.update([.microphone]).isEmpty)
        #expect(episodes.update([.microphone, .systemAudio]) == [.began(.systemAudio)])
        #expect(episodes.update([]) == [.ended(.microphone), .ended(.systemAudio)])
        #expect(episodes.update([.microphone]) == [.began(.microphone)])
    }
}

// MARK: - Watcher

private final class RecordingNotifier: SilentAudioNotifying {
    var posted: [SilentSource] = []
    var removed: [SilentSource] = []
    func post(_ source: SilentSource) { posted.append(source) }
    func remove(_ source: SilentSource) { removed.append(source) }
}

@MainActor
struct SilentAudioWatcherTests {
    private final class Clock {
        var now: TimeInterval = 0
    }

    private let clock = Clock()
    private let notifier = RecordingNotifier()
    private let watcher: SilentAudioWatcher

    init() {
        let clock = clock
        watcher = SilentAudioWatcher(notifier: notifier, now: { clock.now })
    }

    @Test("A dead mic posts one notification and shows a warning until sound returns")
    func micEpisode() {
        var mic = SignalActivity(armedAt: 0, lastBufferAt: 0)
        let system = SignalActivity(armedAt: 0, lastBufferAt: 0, lastSignalAt: 0)
        watcher.watch(mic: { mic }, system: { system })

        for second in 1...30 {
            clock.now = TimeInterval(second)
            mic.lastBufferAt = clock.now
            watcher.tick()
        }
        // System audio stalls too here, but that is not what this test is about.
        #expect(watcher.silentSources.contains(.microphone))
        #expect(notifier.posted.filter { $0 == .microphone }.count == 1)

        mic.lastSignalAt = clock.now
        watcher.tick()
        #expect(!watcher.silentSources.contains(.microphone))
        #expect(notifier.removed == [.microphone])
    }

    @Test("System silence warns only while a meeting is detected")
    func systemNeedsMeeting() {
        var evidence = MeetingEvidence.none
        watcher.meetingEvidence = { evidence }
        var system = SignalActivity(armedAt: 0, lastBufferAt: 0, generationStartedAt: 0)
        let mic = SignalActivity(armedAt: 0, lastBufferAt: 0, lastSignalAt: 0)
        watcher.watch(mic: { mic }, system: { system })

        func advance(to time: TimeInterval) {
            clock.now = time
            system.lastBufferAt = time
            watcher.tick()
        }

        advance(to: 300)
        #expect(!watcher.silentSources.contains(.systemAudio))

        evidence = .call
        advance(to: 301)
        advance(to: 420)
        #expect(!watcher.silentSources.contains(.systemAudio))
        advance(to: 421)
        #expect(watcher.silentSources.contains(.systemAudio))
        #expect(notifier.posted.contains(.systemAudio))

        evidence = .none
        advance(to: 422)
        #expect(!watcher.silentSources.contains(.systemAudio))
        #expect(notifier.removed.contains(.systemAudio))
    }

    /// The recorder opens the mic itself, so an idle meeting app plus that
    /// mic looks like a meeting. Trust it only when it came first.
    @Test("Mic-and-app evidence counts only when the meeting came before the recording", arguments: [
        (true, true),
        (false, false),
    ])
    func micAndAppEvidence(predates: Bool, expectWarning: Bool) {
        var evidence: MeetingEvidence = predates ? .micAndApp : .none
        watcher.meetingEvidence = { evidence }
        var system = SignalActivity(armedAt: 0, lastBufferAt: 0, generationStartedAt: 0)
        let mic = SignalActivity(armedAt: 0, lastBufferAt: 0, lastSignalAt: 0)
        watcher.watch(mic: { mic }, system: { system })

        evidence = .micAndApp
        for time in stride(from: 1.0, through: 300, by: 1) {
            clock.now = time
            system.lastBufferAt = time
            watcher.tick()
        }
        #expect(watcher.silentSources.contains(.systemAudio) == expectWarning)
    }

    @Test("Leftover warnings from an earlier run are removed for every source")
    func leftoverNotifications() {
        let leftovers = RecordingNotifier()
        SilentAudioWatcher.removeLeftoverNotifications(using: leftovers)
        #expect(leftovers.removed == SilentSource.allCases)
    }

    @Test("Stop takes every warning down and removes its notification")
    func stopClears() {
        let dead = SignalActivity(armedAt: 0)
        watcher.watch(mic: { dead }, system: { dead })
        clock.now = 60
        watcher.tick()
        #expect(watcher.silentSources == [.microphone, .systemAudio])

        watcher.stop()
        #expect(watcher.silentSources.isEmpty)
        #expect(Set(notifier.removed) == [.microphone, .systemAudio])

        watcher.tick()
        #expect(watcher.silentSources.isEmpty, "no source after stop")
    }
}

// MARK: - Posted notification

struct SilentAudioNotificationRequestTests {
    /// Routing must use the category the real request carries, not one the
    /// test assumes.
    @Test("The posted warning routes a click to no action", arguments: SilentSource.allCases)
    func postedRequestRoutesToNone(source: SilentSource) {
        let request = NotificationManager.silentSourceRequest(source)
        #expect(request.identifier == NotificationManager.silentSourceIdentifier(source))
        #expect(request.content.categoryIdentifier == NotificationManager.silentAudioCategory)
        #expect(NotificationManager.intent(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            categoryIdentifier: request.content.categoryIdentifier
        ) == .none)
    }
}
