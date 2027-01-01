import Foundation
import Testing
@testable import TranscribeerCore

struct FirstLoadGateStressTests {
    private struct Boom: Error {}

    /// Waiters at a higher priority than the first caller must not spin on the
    /// finished first load while the first caller still waits to clear it.
    @Test(.timeLimit(.minutes(10)), arguments: [true, false])
    func waitersAtHigherPriorityFinish(firstFails: Bool) async {
        for _ in 0..<100 {
            let gate = FirstLoadGate()
            let first = Task(priority: .background) {
                _ = try? await gate.run(key: "k") { () async throws -> Int in
                    try await Task.sleep(for: .milliseconds(2))
                    if firstFails { throw Boom() }
                    return 1
                }
            }
            try? await Task.sleep(for: .milliseconds(1))
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<8 {
                    group.addTask(priority: .high) {
                        _ = try? await gate.run(key: "k") { 2 }
                    }
                }
            }
            await first.value
        }
    }
}
