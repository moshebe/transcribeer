import CaptureCore
import Foundation

/// The capture monitors of the recording that runs now. The recording page
/// reads them; the capture writes them.
struct LiveCapture {
    let mic: SignalActivityMonitor
    let system: SignalActivityMonitor
    let writeHealth: WriteHealthMonitor
}

/// What the recording page shows for one source.
enum SourceLevelStatus: Equatable {
    /// Sound arrives at a level that records well.
    case good
    /// Sound arrives, but it was quiet for the last few seconds.
    case quiet
    /// `SilentAudioWatcher` reports the source as silent.
    case silent
    /// The source's audio cannot be written to its file.
    case notSaved

    /// True for a state the user must act on.
    var needsAttention: Bool { self == .silent || self == .notSaved }
}

/// One source's meter: fill from 0 to 1 and the status.
struct SourceLevel: Equatable {
    var meter: Double = 0
    var status: SourceLevelStatus = .quiet
    /// When the source was last at a good level (`systemUptime` seconds).
    var lastGoodAt: TimeInterval?
}

/// Live level meter for the recording page.
///
/// Cheap by design: the capture only keeps the loudest peak per stream, and
/// this model reads it a few times a second, only while the page is on
/// screen (the page cancels `run`). When the window is hidden nothing polls.
@Observable
@MainActor
final class LiveLevelMonitor {
    private(set) var mic = SourceLevel()
    private(set) var system = SourceLevel()

    /// The meter shows -60 dBFS to 0 dBFS.
    nonisolated static let floorDecibels: Float = -60
    /// A peak above this is a good level (about -45 dBFS).
    nonisolated static let goodPeak: Float = 0.0056
    /// How long a good level holds the "good" status, so the text does not
    /// flicker between words in a normal pause.
    nonisolated static let goodHoldSeconds: TimeInterval = 3
    /// How far the meter falls in one second. It rises at once.
    nonisolated static let fallPerSecond = 1.5

    /// Meter fill (0...1) for a linear peak (0...1), on a decibel scale.
    nonisolated static func meter(forPeak peak: Float) -> Double {
        guard peak > 0 else { return 0 }
        let decibels = 20 * log10(min(peak, 1))
        let fill = (decibels - floorDecibels) / -floorDecibels
        return Double(min(max(fill, 0), 1))
    }

    /// What one read of the capture found.
    struct Reading {
        var micPeak: Float = 0
        var systemPeak: Float = 0
        var silent: Set<SilentSource> = []
        var health = WriteHealth()
    }

    /// Update both meters from one reading. `elapsed` is the time since the
    /// last reading, for the fall of the meter.
    func update(_ reading: Reading, now: TimeInterval, elapsed: TimeInterval) {
        let micNext = Self.next(
            mic,
            peak: reading.micPeak,
            problem: Self.problem(.microphone, WriteHealthMonitor.micSource, in: reading),
            now: now,
            elapsed: elapsed,
        )
        let systemNext = Self.next(
            system,
            peak: reading.systemPeak,
            problem: Self.problem(.systemAudio, WriteHealthMonitor.systemSource, in: reading),
            now: now,
            elapsed: elapsed,
        )
        // Write only changes: each write redraws the page.
        if micNext != mic { mic = micNext }
        if systemNext != system { system = systemNext }
    }

    /// Read the capture every `interval` until the task is cancelled.
    func run(
        capture: LiveCapture,
        silent: @escaping @MainActor () -> Set<SilentSource>,
        interval: Duration,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    ) async {
        var last = now()
        // Drop the peak from the time the page was hidden.
        _ = capture.mic.takePeakLevel()
        _ = capture.system.takePeakLevel()
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            let current = now()
            let reading = Reading(
                micPeak: capture.mic.takePeakLevel(),
                systemPeak: capture.system.takePeakLevel(),
                silent: silent(),
                health: capture.writeHealth.snapshot(),
            )
            update(reading, now: current, elapsed: current - last)
            last = current
        }
    }

    /// `.notSaved` or `.silent` when the source has that problem, else nil.
    /// Audio that cannot be saved is the worse one.
    static func problem(_ source: SilentSource, _ writeSource: String, in reading: Reading) -> SourceLevelStatus? {
        let health = reading.health
        if health.failures[writeSource] != nil || health.unconvertible[writeSource] != nil { return .notSaved }
        return reading.silent.contains(source) ? .silent : nil
    }

    static func next(
        _ level: SourceLevel,
        peak: Float,
        problem: SourceLevelStatus?,
        now: TimeInterval,
        elapsed: TimeInterval,
    ) -> SourceLevel {
        var next = level
        let target = meter(forPeak: peak)
        let fallen = level.meter - fallPerSecond * max(elapsed, 0)
        next.meter = max(target, fallen, 0)
        if peak >= goodPeak { next.lastGoodAt = now }
        next.status = if let problem {
            problem
        } else if let lastGoodAt = next.lastGoodAt, now - lastGoodAt < goodHoldSeconds {
            .good
        } else {
            .quiet
        }
        return next
    }
}
