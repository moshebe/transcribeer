import CaptureCore
import Foundation

/// A capture stream the live silent-audio warning watches.
enum SilentSource: String, CaseIterable, Sendable {
    case microphone
    case systemAudio

    /// Short line for the menu bar menu.
    var menuText: String {
        switch self {
        case .microphone: "⚠ No sound from the microphone"
        case .systemAudio: "⚠ No sound from other apps"
        }
    }

    var notificationTitle: String {
        switch self {
        case .microphone: "No sound from your microphone"
        case .systemAudio: "No sound from the meeting"
        }
    }

    var notificationBody: String {
        switch self {
        case .microphone:
            "Transcribeer gets pure silence from the microphone, so your voice is not recorded. "
                + "Check that the MacBook lid is open and the mic is not muted. The recording continues."
        case .systemAudio:
            "Transcribeer gets no sound from other apps, so the other side may not be recorded. "
                + "Check System Audio Recording in System Settings > Privacy & Security. "
                + "The recording continues."
        }
    }
}

/// Decides, from `SignalActivity` snapshots, when a source is silent in a way
/// worth a warning. Pure: all times are injected `systemUptime` seconds.
///
/// Microphone: a live mic always sends some noise, even in a silent room. So
/// any stretch of `micSilenceSeconds` with no non-zero sample — exact zeros or
/// no buffers at all — means the mic is dead.
///
/// System audio: exact zeros are normal there; nobody plays sound between
/// remarks, and an in-person meeting has no system audio at all. So it warns
/// only on two signs that capture itself is broken:
/// - the tap delivers no buffers for `systemStallSeconds` (it normally
///   delivers buffers all the time, zeros included);
/// - during a detected meeting, the current capture has delivered no
///   non-zero sample since the meeting began, for `systemSilenceSeconds`.
///   A missing System Audio Recording permission looks exactly like this.
///   Once the call was heard, later silence is most likely a quiet call, so
///   it does not warn.
struct SilentAudioRule: Equatable {
    var micSilenceSeconds: TimeInterval = 10
    var systemStallSeconds: TimeInterval = 15
    var systemSilenceSeconds: TimeInterval = 120

    func isMicrophoneSilent(_ activity: SignalActivity, now: TimeInterval) -> Bool {
        guard let armedAt = activity.armedAt else { return false }
        let since = max(activity.lastSignalAt ?? armedAt, armedAt)
        return now - since >= micSilenceSeconds
    }

    /// - Parameter meetingSince: when the current meeting was detected, or nil
    ///   when no meeting is in progress.
    func isSystemAudioSilent(
        _ activity: SignalActivity,
        now: TimeInterval,
        meetingSince: TimeInterval?
    ) -> Bool {
        guard let armedAt = activity.armedAt else { return false }
        let lastBuffer = max(activity.lastBufferAt ?? armedAt, armedAt)
        if now - lastBuffer >= systemStallSeconds { return true }

        guard let meetingSince else { return false }
        let captureSince = activity.generationStartedAt ?? armedAt
        let since = max(captureSince, meetingSince, armedAt)
        // Sound from before this meeting (or this capture) proves nothing
        // about the call.
        if let lastSignalAt = activity.lastSignalAt, lastSignalAt >= since { return false }
        return now - since >= systemSilenceSeconds
    }

    func silentSources(
        mic: SignalActivity,
        system: SignalActivity,
        now: TimeInterval,
        meetingSince: TimeInterval?
    ) -> Set<SilentSource> {
        var sources: Set<SilentSource> = []
        if isMicrophoneSilent(mic, now: now) { sources.insert(.microphone) }
        if isSystemAudioSilent(system, now: now, meetingSince: meetingSince) {
            sources.insert(.systemAudio)
        }
        return sources
    }
}

/// Turns the set of silent sources into episode edges, so each silent stretch
/// gives exactly one "began" and one "ended".
struct SilenceEpisodes: Equatable {
    enum Change: Equatable {
        case began(SilentSource)
        case ended(SilentSource)
    }

    private(set) var active: Set<SilentSource> = []

    mutating func update(_ silent: Set<SilentSource>) -> [Change] {
        let began = silent.subtracting(active)
        let ended = active.subtracting(silent)
        active = silent
        // Stable order keeps logs and tests deterministic.
        return SilentSource.allCases.compactMap { source in
            if began.contains(source) { return .began(source) }
            if ended.contains(source) { return .ended(source) }
            return nil
        }
    }
}
