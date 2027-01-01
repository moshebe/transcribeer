import Foundation

/// Decides what a recording does when the sessions volume runs low on space.
/// Pure: no I/O except `freeBytes(at:)`, which reads one volume attribute.
enum DiskSpacePolicy {
    enum Decision: Equatable {
        case ok
        case warn
        case stop
    }

    /// Below this, warn once per recording.
    static let warnBelowBytes: Int64 = 2_000_000_000
    /// Below this, stop the recording so the files can still be saved.
    static let stopBelowBytes: Int64 = 500_000_000

    /// Bytes the capture writes per second of recording.
    ///
    /// `SourceTrackWriter` writes two CAF sidecars (mic and system), each
    /// Linear PCM, 1 channel. With no bit depth in its settings, `AVAudioFile`
    /// stores 16-bit integer samples: 2 bytes per frame. At the usual 48 kHz
    /// device rate that is 96,000 B/s per sidecar. A test write of 60 s with
    /// the same settings made a 5,764,096 byte file (5,760,000 audio bytes).
    static let captureBytesPerSecond: Int64 = 2 * 48_000 * 2
    /// `AudioMixer` writes `audio.m4a` at stop: AAC at 128 kbit/s.
    /// That space must still be free when the recording ends.
    static let mixBytesPerSecond: Int64 = 128_000 / 8
    /// Disk use per second of recording, the capture and the final mix together.
    static let recordingBytesPerSecond = captureBytesPerSecond + mixBytesPerSecond

    /// `nil` (volume unknown) is `.ok`: never warn or stop on a guess.
    static func decide(freeBytes: Int64?) -> Decision {
        guard let freeBytes else { return .ok }
        if freeBytes < stopBelowBytes { return .stop }
        if freeBytes < warnBelowBytes { return .warn }
        return .ok
    }

    /// Whole minutes of recording left before the guard stops it at
    /// `stopBelowBytes`. Never negative.
    static func minutesLeft(
        freeBytes: Int64,
        bytesPerSecond: Int64 = recordingBytesPerSecond
    ) -> Int {
        guard bytesPerSecond > 0 else { return 0 }
        let usable = max(freeBytes - stopBelowBytes, 0)
        return Int(usable / bytesPerSecond / 60)
    }

    /// Free space for the volume that holds `url`, counting purgeable space
    /// the system frees on demand. `nil` when the volume can't be read.
    ///
    /// Uses the "important usage" key on purpose: the plain available
    /// capacity ignores purgeable space and warns too often.
    static func freeBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        return reconcile(
            important: values?.volumeAvailableCapacityForImportantUsage,
            plain: values?.volumeAvailableCapacity
        )
    }

    /// The important-usage value can read 0 on a healthy volume (seen on CI
    /// runners), and 0 stops the recording. It counts purgeable space, so it
    /// is never truly below the plain value: when it reads 0 (or nothing),
    /// trust the plain value instead. A 0 from both is a full disk.
    static func reconcile(important: Int64?, plain: Int?) -> Int64? {
        if let important, important > 0 { return important }
        guard let plain else { return important == 0 ? nil : important }
        return Int64(plain)
    }
}

/// Notify-once state for one recording. `ok → warn → warn → stop` gives one
/// warning, then one stop notification.
struct LowDiskAlerts: Equatable {
    enum Action: Equatable {
        case warn
        case stop
    }

    private(set) var warned = false
    private(set) var stopped = false

    /// The notification to send for a new decision, or `nil` for none.
    ///
    /// At preflight (`isPreflight`) a `.stop` decision only warns: the
    /// preflight never blocks a recording.
    mutating func update(_ decision: DiskSpacePolicy.Decision, isPreflight: Bool = false) -> Action? {
        guard !stopped else { return nil }
        switch decision {
        case .ok:
            return nil
        case .warn:
            return warnOnce()
        case .stop where isPreflight:
            return warnOnce()
        case .stop:
            stopped = true
            return .stop
        }
    }

    private mutating func warnOnce() -> Action? {
        guard !warned else { return nil }
        warned = true
        return .warn
    }
}
