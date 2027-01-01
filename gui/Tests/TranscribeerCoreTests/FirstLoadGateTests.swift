import Foundation
import Testing
@testable import TranscribeerCore

/// Tracks how many loads run at once.
private actor LoadProbe {
    private(set) var active = 0
    private(set) var maxActive = 0
    private(set) var started = 0
    /// Set when a load begins while the very first load is still running.
    private(set) var overlappedFirst = false
    private var firstEnded = false

    func begin() -> Int {
        started += 1
        if started > 1, !firstEnded { overlappedFirst = true }
        active += 1
        maxActive = max(maxActive, active)
        return started
    }

    func end(order: Int) {
        if order == 1 { firstEnded = true }
        active -= 1
    }
    /// Returns once two loads run at the same time, or after 30 s. A load
    /// that waits here stays active until a second one starts, so the test
    /// does not depend on how fast the machine starts tasks. If the gate
    /// runs loads one at a time, no second one starts and `maxActive` stays 1.
    func waitForOverlap() async {
        for _ in 0..<6_000 where maxActive < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private struct LoadFailed: Error {}

struct FirstLoadGateTests {
    @Test("The first load runs alone; the rest wait for it")
    func firstLoadRunsAlone() async throws {
        let gate = FirstLoadGate()
        let probe = LoadProbe()

        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await gate.run(key: "model") {
                        let order = await probe.begin()
                        try await Task.sleep(for: .milliseconds(order == 1 ? 50 : 5))
                        await probe.end(order: order)
                        return order
                    }
                }
            }
            return try await group.reduce(into: [Int]()) { $0.append($1) }
        }

        #expect(results.count == 6)
        #expect(await probe.overlappedFirst == false)
    }

    @Test("Once warm, loads for the key run in parallel")
    func warmLoadsRunInParallel() async throws {
        let gate = FirstLoadGate()
        _ = try await gate.run(key: "model") { 0 }

        let probe = LoadProbe()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    _ = try await gate.run(key: "model") {
                        let order = await probe.begin()
                        await probe.waitForOverlap()
                        await probe.end(order: order)
                        return 0
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await probe.maxActive > 1)
    }

    @Test("A failed first load lets the next caller retry")
    func failedFirstLoadRetries() async throws {
        let gate = FirstLoadGate()
        await #expect(throws: LoadFailed.self) {
            _ = try await gate.run(key: "model") { () -> Int in throw LoadFailed() }
        }
        let value = try await gate.run(key: "model") { 42 }
        #expect(value == 42)
    }

    @Test("Different keys don't block each other")
    func keysAreIndependent() async throws {
        let gate = FirstLoadGate()
        let probe = LoadProbe()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for key in ["a", "b"] {
                group.addTask {
                    _ = try await gate.run(key: key) {
                        let order = await probe.begin()
                        await probe.waitForOverlap()
                        await probe.end(order: order)
                        return 0
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await probe.maxActive == 2)
    }
}
