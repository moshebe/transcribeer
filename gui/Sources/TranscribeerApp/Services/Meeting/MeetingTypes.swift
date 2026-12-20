import Foundation

// MARK: - Meeting App Detection

/// A running application that may host meetings.
struct MeetingApp: Sendable, Hashable, Codable {
    let bundleID: String
    let name: String
}

/// A single entry in the known-apps table.
struct MeetingAppEntry: Sendable, Hashable {
    let bundleID: String
    let displayName: String
    /// Bundle ID of the process whose termination signals that the meeting is over.
    /// When `nil`, falls back to `bundleID` (end = user quit the whole app).
    ///
    /// Example: Zoom's main app (`us.zoom.xos`) can stay running after a call ends;
    /// the meeting-only helper (`us.zoom.CptHost`) exits the instant you leave. Watching
    /// the helper gives a precise "meeting over" signal.
    let endProcessBundleID: String?
    /// Bundle ID prefix of the processes that carry this app's call audio.
    /// When set, the app counts as in a meeting only while those processes
    /// capture the microphone and play audio (see `AppAudioActivity`), and the
    /// meeting ends when they stop using audio, even if the app keeps running.
    ///
    /// Example: Slack runs all day; a huddle is the only time a Slack process
    /// both records and plays audio.
    let audioProcessPrefix: String?

    init(
        bundleID: String,
        displayName: String,
        endProcessBundleID: String? = nil,
        audioProcessPrefix: String? = nil,
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.endProcessBundleID = endProcessBundleID
        self.audioProcessPrefix = audioProcessPrefix
    }

    /// Process to watch for termination — `endProcessBundleID` if set, else `bundleID`.
    var effectiveEndProcessBundleID: String {
        endProcessBundleID ?? bundleID
    }
}

// MARK: - Meeting Evidence

/// How sure the detector is that a call is in progress.
enum MeetingEvidence: Sendable, Equatable {
    case none
    /// A meeting app runs and some process uses the mic. While Transcribeer
    /// records, that process can be Transcribeer itself, with the app idle.
    case micAndApp
    /// The camera is on, or a call-only process (Zoom's meeting helper) runs.
    case call
}

// MARK: - Detection Trigger

/// Tracks which signal is keeping detection active.
enum MeetingDetectionTrigger: Sendable, Equatable {
    case camera
    case micAndApp
}
