import CaptureCore
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "write-failure")

/// Posts the write failure notifications. A seam so tests do not touch
/// `UNUserNotificationCenter`.
protocol WriteFailureNotifying {
    func stopped()
    /// One source's audio cannot be converted; the other keeps saving.
    func unconvertible(source: String)
}

struct WriteFailureNotifier: WriteFailureNotifying {
    func stopped() { NotificationManager.notifyWriteFailureStopped() }
    func unconvertible(source: String) { NotificationManager.notifyUnconvertibleSource(source) }
}

/// Stops the recording when the capture files cannot be written, e.g. the
/// sessions drive was removed. Without it the capture only logs each failed
/// write and the audio is lost with no warning.
///
/// Reads the capture's `WriteHealth` once per second, like
/// `SilentAudioWatcher`. It stops only while failures go on: the run started
/// `stopAfterSeconds` ago, the last failure is recent, and there were
/// enough of them. One failed write followed by a source that sends nothing
/// (a Bluetooth mic restarting) is not a lost drive. It stops the way
/// `LowDiskGuard` does: `onStop` asks the normal pipeline to end, which
/// keeps what was already saved.
///
/// Audio of one source that cannot be converted only warns: the other
/// source still saves, so stopping would lose more.
@MainActor
final class WriteFailureGuard {
    /// Receives one line per stop or warning, for the session run log. A
    /// removed drive can lose this line too; it is written where possible.
    var log: @MainActor (String) -> Void = { _ in }
    /// Stops the recording. Set by the app layer.
    var onStop: @MainActor () -> Void = {}

    nonisolated static let stopAfterSeconds: TimeInterval = 5
    /// A run whose last failure is older than this has paused, not gone on.
    static let recentSeconds: TimeInterval = 2
    /// Buffers come about 10 times a second, so 5 s of failures is many more.
    static let minimumFailures = 10
    static let pollInterval: Duration = .seconds(1)

    private let notifier: WriteFailureNotifying
    private let now: () -> TimeInterval
    private var readHealth: (() -> WriteHealth)?
    private var stopped = false
    private var warnedSources: Set<String> = []
    private var pollTask: Task<Void, Never>?

    init(
        notifier: WriteFailureNotifying = WriteFailureNotifier(),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.notifier = notifier
        self.now = now
    }

    func start(_ health: WriteHealthMonitor) {
        watch(health.snapshot)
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
    func watch(_ readHealth: @escaping () -> WriteHealth) {
        stop()
        self.readHealth = readHealth
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        readHealth = nil
        stopped = false
        warnedSources = []
    }

    func tick() {
        guard let health = readHealth?() else { return }
        warnUnconvertible(health.unconvertible)
        let now = now()
        guard let run = health.failures.values.first(where: { Self.isOngoing($0, now: now) }) else { return }
        if !stopped {
            stopped = true
            logger.error("capture writes failing for \(Self.stopAfterSeconds, privacy: .public)s; stopping")
            log("capture writes failed for \(Int(Self.stopAfterSeconds))s, stopping recording: \(run.lastError)")
            notifier.stopped()
        }
        // Ask again on each check: a stop sent while the capture is still
        // starting can be lost, as in `LowDiskGuard`.
        onStop()
    }

    static func isOngoing(_ run: WriteFailureRun, now: TimeInterval) -> Bool {
        now - run.firstAt >= stopAfterSeconds
            && now - run.lastAt < recentSeconds
            && run.count >= minimumFailures
    }

    private func warnUnconvertible(_ unconvertible: [String: String]) {
        for (source, reason) in unconvertible.sorted(by: { $0.key < $1.key }) where !warnedSources.contains(source) {
            warnedSources.insert(source)
            logger.warning("audio cannot be converted source=\(source, privacy: .public)")
            log("audio cannot be saved source=\(source): \(reason); recording continues")
            notifier.unconvertible(source: source)
        }
    }
}
