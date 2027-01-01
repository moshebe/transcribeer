import Foundation

/// A clock that only moves when a test calls `advance(by:)`. Pass `sleep` to
/// code that waits (`MeetingDetector(sleep:)`): its delays then take no real time.
///
/// Determinism: `sleep` runs on the main actor, so a woken task goes back
/// on the main actor's queue, in order. After each wake, `advance` yields
/// the main actor several times, so the woken work runs to its next wait
/// before the test checks anything. The speed of the machine does not change
/// that order. Fakes the code awaits must be main-actor too, so no work
/// leaves the main actor.
final class TestClock: @unchecked Sendable {
    private struct Sleeper {
        let id: Int
        let deadline: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    /// Main-actor jobs a woken task may need to reach its next wait. The
    /// detector needs 2 or 3 (a task wakes, starts a new task, that one
    /// sleeps); the rest is room to spare. Not more: each yield waits behind
    /// every other main-actor job, so many yields slow the other tests.
    private static let yieldsPerStep = 10

    private let lock = NSLock()
    private var current: Duration = .zero
    private var sleepers: [Sleeper] = []
    private var nextID = 0

    /// Time since the clock was made.
    var now: Duration {
        lock.withLock { current }
    }

    /// Tasks waiting on the clock.
    var sleeperCount: Int {
        lock.withLock { sleepers.count }
    }

    /// Wait until `advance` moves the clock `duration` further. Throws
    /// `CancellationError` when the task is cancelled, as `Task.sleep` does.
    @MainActor
    func sleep(_ duration: Duration) async throws {
        let id = lock.withLock {
            nextID += 1
            return nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Under the lock: a cancel on another thread comes either
                // before this check or after the sleeper is in the list.
                let cancelled = lock.withLock {
                    if Task.isCancelled { return true }
                    sleepers.append(Sleeper(id: id, deadline: current + duration, continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Move the clock `duration` forward. Sleepers wake in deadline order,
    /// and the work each wake starts runs before the next one wakes.
    @MainActor
    func advance(by duration: Duration) async {
        // Work the test started (an emitted signal) first reaches its wait
        // at the current time, not at the new one.
        await drain()
        let target = lock.withLock { current + duration }
        while let due = takeNextDue(until: target) {
            for sleeper in due { sleeper.continuation.resume() }
            await drain()
        }
        lock.withLock { current = target }
        await drain()
    }

    /// Give queued main-actor work a chance to run, without moving the clock.
    @MainActor
    func drain() async {
        for _ in 0..<Self.yieldsPerStep { await Task.yield() }
    }

    /// Sleepers with the earliest deadline at or before `target`; the clock
    /// moves to that deadline.
    private func takeNextDue(until target: Duration) -> [Sleeper]? {
        lock.withLock {
            guard let next = sleepers.map(\.deadline).min(), next <= target else { return nil }
            current = next
            let due = sleepers.filter { $0.deadline == next }
            sleepers.removeAll { $0.deadline == next }
            return due
        }
    }
}
