import Foundation

/// Aggregates per-chunk progress into a single smooth `(0..1)` fraction.
///
/// The old `ProgressCounter` only ticked when an API call returned, so the
/// bar sat frozen for a full chunk's wall-time then jumped by `1/total`.
/// For 10-min cloud chunks that's tens of seconds of "is it still working?"
/// uncertainty per step.
///
/// This tracker instead emits a continuous estimate at ~4 Hz:
///
///     progress = Σ chunk_fraction / total_chunks
///
/// where `chunk_fraction` is:
///   - 1.0           for completed chunks
///   - min(0.95, elapsed / expected_wall_time)   for in-flight chunks
///   - 0.0           for pending chunks
///
/// `expected_wall_time` is the running mean of wall-times of completed
/// chunks; until the first one finishes, we bootstrap with ~10× realtime
/// (e.g. 60 s for a 600 s audio chunk) so the bar moves immediately.
///
/// Lock-based rather than an actor so the per-chunk hooks can be called
/// synchronously from inside the task-group children without `await`.
/// Same `@unchecked Sendable` pattern as `ProgressSink` in
/// `TranscriptionService`.
///
/// `internal` access (instead of `private`) so unit tests can drive it
/// directly without round-tripping through `URLSession`.
final class CloudProgressTracker: @unchecked Sendable {
    /// Snapshot of the tracker's externally-visible state. Counts are
    /// included alongside the fraction so the UI can render "Transcribing
    /// 3 of 6 chunks" without re-deriving the counts from the float.
    struct Snapshot: Sendable, Equatable {
        let fraction: Double
        let completed: Int
        let inFlight: Int
        let total: Int
    }

    private enum State {
        case pending
        case inFlight(startedAt: Date)
        case done
    }

    private let lock = NSLock()
    private var states: [State]
    private var meanWallSeconds: Double
    private var completedCount: Int = 0
    private var lastEmittedFraction: Double = -1
    private let emit: (@Sendable (Snapshot) -> Void)?
    private var heartbeat: Task<Void, Never>?

    /// Cap on the in-flight estimate. Keeping a chunk under 1.0 until its
    /// API call actually returns avoids the bar hitting 100 % prematurely
    /// when our `meanWallSeconds` estimate is too optimistic.
    private static let inFlightCap: Double = 0.95

    /// Minimum change before a new value is forwarded. 0.5 percentage points
    /// is well below the smallest visible motion on a typical 200 px bar.
    private static let emitThreshold: Double = 0.005

    /// Heartbeat cadence. 4 Hz is fast enough that the bar feels alive
    /// without flooding the main actor.
    private static let heartbeatInterval: UInt64 = 250_000_000  // 250 ms

    /// Bootstrap real-time factor: 10× realtime is a reasonable guess for
    /// whisper-1 / gpt-4o-transcribe on a fast connection. It only matters
    /// until the first chunk completes, after which `meanWallSeconds` is
    /// driven by real measurements.
    private static let bootstrapRealtimeFactor: Double = 10

    init(
        total: Int,
        audioSecondsPerChunk: Double,
        emit: (@Sendable (Snapshot) -> Void)?
    ) {
        self.states = Array(repeating: .pending, count: total)
        self.meanWallSeconds = max(5, audioSecondsPerChunk / Self.bootstrapRealtimeFactor)
        self.emit = emit
    }

    /// Spawn the heartbeat. Idempotent — calling start twice replaces the
    /// previous task.
    func start() {
        heartbeat?.cancel()
        let interval = Self.heartbeatInterval
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                self?.tick()
            }
        }
    }

    /// Cancel the heartbeat and force-emit a final snapshot so the bar
    /// lands cleanly. Safe to call from `defer` because it's synchronous.
    func stop(finalFraction: Double = 1.0) {
        heartbeat?.cancel()
        heartbeat = nil
        let finalSnapshot = lock.withLock {
            let total = states.count
            return Snapshot(
                fraction: finalFraction,
                completed: total,
                inFlight: 0,
                total: total
            )
        }
        emitIfNeeded(finalSnapshot, force: true)
    }

    func markStarted(_ index: Int) {
        lock.withLock {
            guard states.indices.contains(index) else { return }
            states[index] = .inFlight(startedAt: Date())
        }
        // State edge: force emit so the UI sees `inFlight` count climb even
        // when the fraction barely moved (e.g. starting the 2nd of 6
        // chunks bumps fraction by ~0 but the count is meaningful).
        tick(force: true)
    }

    func markCompleted(_ index: Int) {
        lock.withLock {
            guard states.indices.contains(index) else { return }
            if case let .inFlight(start) = states[index] {
                let wall = Date().timeIntervalSince(start)
                completedCount += 1
                let n = Double(completedCount)
                meanWallSeconds = ((meanWallSeconds * (n - 1)) + wall) / n
            }
            states[index] = .done
        }
        // State edge: same rationale as markStarted.
        tick(force: true)
    }

    private func tick(force: Bool = false) {
        let snapshot = lock.withLock { computeSnapshotLocked() }
        emitIfNeeded(snapshot, force: force)
    }

    /// Caller must hold `lock`.
    private func computeSnapshotLocked() -> Snapshot {
        let total = states.count
        guard total > 0 else {
            return Snapshot(fraction: 0, completed: 0, inFlight: 0, total: 0)
        }
        let now = Date()
        var sum: Double = 0
        var completed = 0
        var inFlight = 0
        for state in states {
            switch state {
            case .pending:
                break
            case .done:
                sum += 1
                completed += 1
            case let .inFlight(start):
                let elapsed = now.timeIntervalSince(start)
                let expected = max(meanWallSeconds, 1)
                sum += min(Self.inFlightCap, elapsed / expected)
                inFlight += 1
            }
        }
        return Snapshot(
            fraction: sum / Double(total),
            completed: completed,
            inFlight: inFlight,
            total: total
        )
    }

    /// Emit if either:
    ///  - `force` is set (used by `stop` and start/complete edges so the
    ///    UI sees every state transition regardless of fraction motion), or
    ///  - the fraction moved by at least `emitThreshold` since last emit.
    private func emitIfNeeded(_ snapshot: Snapshot, force: Bool) {
        let shouldEmit = lock.withLock {
            let delta = abs(snapshot.fraction - lastEmittedFraction)
            let cross = force || lastEmittedFraction < 0 || delta >= Self.emitThreshold
            if cross { lastEmittedFraction = snapshot.fraction }
            return cross
        }
        if shouldEmit { emit?(snapshot) }
    }
}
