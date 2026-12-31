import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "low-disk")

/// Posts the low disk notifications. A seam so tests do not touch
/// `UNUserNotificationCenter`.
protocol LowDiskNotifying {
    func warn(minutesLeft: Int)
    func stopped()
}

struct LowDiskNotifier: LowDiskNotifying {
    func warn(minutesLeft: Int) { NotificationManager.notifyLowDisk(minutesLeft: minutesLeft) }
    func stopped() { NotificationManager.notifyLowDiskStopped() }
}

/// Watches free space on the sessions volume while recording.
///
/// The first check runs when the recording starts (the preflight). It only
/// warns, even below the stop threshold: it never blocks a recording. Then
/// it checks every 60 s. It warns once per recording. Below the stop
/// threshold it calls `onStop`; the normal pipeline then saves the meeting.
@MainActor
final class LowDiskGuard {
    /// Receives one line per warning or stop, for the session run log.
    var log: @MainActor (String) -> Void = { _ in }
    /// Stops the recording. Set by the app layer.
    var onStop: @MainActor () -> Void = {}

    private let notifier: LowDiskNotifying
    private let pollInterval: Duration
    private var readFreeBytes: (@Sendable () -> Int64?)?
    private var alerts = LowDiskAlerts()
    private var hasChecked = false
    /// Changes on every `start`/`stop`, so a read that finishes after a
    /// `stop` is dropped.
    private var generation = 0
    private var pollTask: Task<Void, Never>?

    /// Never poll faster than this: free space changes slowly, and each
    /// read is a file system call.
    nonisolated static let minimumPollInterval: Duration = .seconds(60)

    init(notifier: LowDiskNotifying = LowDiskNotifier(), pollInterval: Duration = minimumPollInterval) {
        self.notifier = notifier
        self.pollInterval = max(pollInterval, Self.minimumPollInterval)
    }

    /// Check now, then every `pollInterval` until `stop()`.
    func start(freeBytes: @escaping @Sendable () -> Int64?) {
        watch(freeBytes: freeBytes)
        let interval = pollInterval
        pollTask = Task { @MainActor [weak self] in
            await self?.check()
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.check()
            }
        }
    }

    /// Start watching without the poll loop. `start` uses it; tests call
    /// `check()` by hand.
    func watch(freeBytes: @escaping @Sendable () -> Int64?) {
        stop()
        readFreeBytes = freeBytes
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        readFreeBytes = nil
        alerts = LowDiskAlerts()
        hasChecked = false
        generation += 1
    }

    /// Read free space off the main actor, then act on it.
    func check() async {
        guard let readFreeBytes else { return }
        let started = generation
        let free = await Task.detached(priority: .utility) { readFreeBytes() }.value
        guard started == generation else { return }
        apply(freeBytes: free)
    }

    private func apply(freeBytes: Int64?) {
        let isPreflight = !hasChecked
        hasChecked = true
        let decision = DiskSpacePolicy.decide(freeBytes: freeBytes)
        let action = alerts.update(decision, isPreflight: isPreflight)
        let free = freeBytes ?? -1
        switch action {
        case .warn:
            let minutes = DiskSpacePolicy.minutesLeft(freeBytes: free)
            logger.warning("low disk: free=\(free, privacy: .public) minutesLeft=\(minutes, privacy: .public)")
            log("low disk warning free=\(free) minutesLeft=\(minutes)")
            notifier.warn(minutesLeft: minutes)
        case .stop:
            logger.warning("low disk: stopping recording free=\(free, privacy: .public)")
            log("low disk stop free=\(free)")
            notifier.stopped()
        case nil:
            break
        }
        // Ask again on every check under the threshold: a stop sent while the
        // capture is still starting can be lost, and `stopRecording` does
        // nothing once the recording has ended.
        if decision == .stop, !isPreflight { onStop() }
    }
}
