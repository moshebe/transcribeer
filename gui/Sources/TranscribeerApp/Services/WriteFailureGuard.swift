import CaptureCore
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "write-failure")

/// Posts the "recording stopped" notification. A seam so tests do not touch
/// `UNUserNotificationCenter`.
protocol WriteFailureNotifying {
    func stopped()
}

struct WriteFailureNotifier: WriteFailureNotifying {
    func stopped() { NotificationManager.notifyWriteFailureStopped() }
}

/// Stops the recording when the capture files cannot be written, e.g. the
/// sessions drive was removed. Without it the capture only logs each failed
/// write and the audio is lost with no warning.
///
/// Reads the capture's `WriteHealth` once per second, like
/// `SilentAudioWatcher`. It stops only after `stopAfterSeconds` of failures
/// with no good write, so one slow or failed write does not end a meeting.
/// It stops the way `LowDiskGuard` does: `onStop` asks the normal pipeline
/// to end, which keeps what was already saved.
@MainActor
final class WriteFailureGuard {
    /// Receives one line when it stops, for the session run log. A removed
    /// drive can lose this line too; it is written where possible.
    var log: @MainActor (String) -> Void = { _ in }
    /// Stops the recording. Set by the app layer.
    var onStop: @MainActor () -> Void = {}

    nonisolated static let stopAfterSeconds: TimeInterval = 5
    static let pollInterval: Duration = .seconds(1)

    private let notifier: WriteFailureNotifying
    private let now: () -> TimeInterval
    private var readHealth: (() -> WriteHealth)?
    private var stopped = false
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
    }

    func tick() {
        guard let health = readHealth?(),
              let since = health.failingSince,
              now() - since >= Self.stopAfterSeconds
        else { return }
        if !stopped {
            stopped = true
            let cause = health.lastError ?? "unknown error"
            logger.error("capture writes failing for \(Self.stopAfterSeconds, privacy: .public)s; stopping")
            log("capture writes failed for \(Int(Self.stopAfterSeconds))s, stopping recording: \(cause)")
            notifier.stopped()
        }
        // Ask again on each check: a stop sent while the capture is still
        // starting can be lost, as in `LowDiskGuard`.
        onStop()
    }
}
