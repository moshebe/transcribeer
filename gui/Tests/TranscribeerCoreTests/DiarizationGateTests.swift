import Foundation
import os
import Testing
@testable import TranscribeerCore

/// One speaker separation at a time: parallel cloud jobs each diarize at
/// their end, and heavy work on this Mac runs one at a time. A broken gate
/// hangs, so each test has a time limit.
@Suite(.timeLimit(.minutes(10)))
struct DiarizationGateTests {
    private struct DiarizerBroke: Error {}

    @Test("Never two runs at once")
    func neverTwoAtOnce() async throws {
        let gate = DiarizationGate()
        let counts = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await gate.run {
                        counts.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                        try await Task.sleep(for: .milliseconds(10))
                        counts.withLock { $0.now -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(counts.withLock { $0.most } == 1)
    }

    @Test("Waiting runs go in the order they came")
    func firstComeFirstServed() async throws {
        let gate = DiarizationGate()
        let holder = Latch()
        let order = OSAllocatedUnfairLock(initialState: [Int]())
        let first = Task { try await gate.run { await holder.wait() } }
        try await waitUntil { await holder.isWaiting }

        var waiters: [Task<Void, Error>] = []
        for index in 1...3 {
            waiters.append(Task { try await gate.run { order.withLock { $0.append(index) } } })
            try await waitUntil { await gate.waitingCount == index }
        }
        await holder.open()
        try await first.value
        for waiter in waiters { try await waiter.value }
        #expect(order.withLock { $0 } == [1, 2, 3])
    }

    @Test("A waiting run that is cancelled stops at once and never runs")
    func cancelWhileWaiting() async throws {
        let gate = DiarizationGate()
        let holder = Latch()
        let ran = OSAllocatedUnfairLock(initialState: false)
        let first = Task { try await gate.run { await holder.wait() } }
        try await waitUntil { await holder.isWaiting }
        let waiter = Task { try await gate.run { ran.withLock { $0 = true } } }
        try await waitUntil { await gate.waitingCount == 1 }

        waiter.cancel()
        // The holder still runs: the cancelled waiter must not wait for it.
        await #expect(throws: CancellationError.self) { try await waiter.value }
        let stillWaiting = await gate.waitingCount
        #expect(stillWaiting == 0)

        await holder.open()
        try await first.value
        #expect(!ran.withLock { $0 })
        let value = try await gate.run { 7 }
        #expect(value == 7, "the gate opens again")
    }

    @Test("A failed run lets the next one go")
    func errorLetsNextGo() async throws {
        let gate = DiarizationGate()
        await #expect(throws: DiarizerBroke.self) {
            try await gate.run { throw DiarizerBroke() }
        }
        let value = try await gate.run { "next" }
        #expect(value == "next")
    }

    @Test("A cancelled run lets the next one go")
    func cancelledRunLetsNextGo() async throws {
        let gate = DiarizationGate()
        let holder = Latch()
        let first = Task { try await gate.run { await holder.wait(); try Task.checkCancellation() } }
        try await waitUntil { await holder.isWaiting }
        let next = Task { try await gate.run { "next" } }
        try await waitUntil { await gate.waitingCount == 1 }

        first.cancel()
        await holder.open()
        await #expect(throws: CancellationError.self) { try await first.value }
        let value = try await next.value
        #expect(value == "next")
    }

    // MARK: - Recording

    @Test("No run starts while a recording runs; it starts when the recording ends")
    func waitsForRecording() async throws {
        let gate = DiarizationGate()
        let stages = StageLog()
        await gate.setRecording(true, revision: 1)
        let job = Task {
            try await DiarizationGate.$stageObserver.withValue({ stages.add($0) }) {
                try await gate.run { "done" }
            }
        }
        try await waitUntil { await gate.waitingCount == 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(stages.all == [.waitingForRecording], "still waiting while the recording runs")

        await gate.setRecording(false, revision: 2)
        let value = try await job.value
        #expect(value == "done")
        #expect(stages.all == [.waitingForRecording, .waitingForTurn, .running])
    }

    @Test("A run that started before the recording finishes; the next one waits for the recording")
    func runningJobFinishes() async throws {
        let gate = DiarizationGate()
        let holder = Latch()
        let first = Task { try await gate.run { await holder.wait(); return 1 } }
        try await waitUntil { await holder.isWaiting }
        await gate.setRecording(true, revision: 1)
        let second = Task { try await gate.run { 2 } }
        try await waitUntil { await gate.waitingCount == 1 }

        await holder.open()
        let firstValue = try await first.value
        #expect(firstValue == 1)
        try await Task.sleep(for: .milliseconds(30))
        let waiting = await gate.waitingCount
        #expect(waiting == 1, "the second run waits for the recording, not only for the first run")

        await gate.setRecording(false, revision: 2)
        let secondValue = try await second.value
        #expect(secondValue == 2)
    }

    @Test("A run that waits for the recording stops at once when it is cancelled")
    func cancelWhileWaitingForRecording() async throws {
        let gate = DiarizationGate()
        let ran = OSAllocatedUnfairLock(initialState: false)
        await gate.setRecording(true, revision: 1)
        let job = Task { try await gate.run { ran.withLock { $0 = true } } }
        try await waitUntil { await gate.waitingCount == 1 }

        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        await gate.setRecording(false, revision: 2)
        let waiting = await gate.waitingCount
        #expect(waiting == 0)
        #expect(!ran.withLock { $0 })
    }

    @Test("A late call with an older revision does not change the recording state")
    func olderRevisionIgnored() async throws {
        let gate = DiarizationGate()
        await gate.setRecording(true, revision: 2)
        await gate.setRecording(false, revision: 1)
        let paused = await gate.isPausedForRecording
        #expect(paused)
        await gate.setRecording(false, revision: 3)
        let value = try await gate.run { 5 }
        #expect(value == 5)
    }

    @Test("A run that waits for another reports waiting for its turn, then running")
    func stagesForTurn() async throws {
        let gate = DiarizationGate()
        let holder = Latch()
        let stages = StageLog()
        let first = Task { try await gate.run { await holder.wait() } }
        try await waitUntil { await holder.isWaiting }
        let second = Task {
            try await DiarizationGate.$stageObserver.withValue({ stages.add($0) }) {
                try await gate.run { }
            }
        }
        try await waitUntil { await gate.waitingCount == 1 }
        await holder.open()
        try await first.value
        try await second.value
        #expect(stages.all == [.waitingForTurn, .running])
    }

    // MARK: - Helpers

    /// Polls `condition` for up to 30 s, below the suite limit. Returns at
    /// once when it holds, so the wide limit costs time only on a failure.
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<6_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("condition not met in time")
    }
}

/// A door that `wait()` stays behind until `open()`.
private actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isWaiting: Bool { !waiters.isEmpty }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Stages a run reported, in order.
private final class StageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [DiarizationGate.Stage] = []
    var all: [DiarizationGate.Stage] { lock.withLock { stages } }
    func add(_ stage: DiarizationGate.Stage) { lock.withLock { stages.append(stage) } }
}
