import Testing
@testable import TranscribeerApp

@MainActor
struct PendingEditTests {
    @Test("Flush saves the last edit at once, and only once")
    func flush() async throws {
        let edit = PendingEdit()
        var saved: [String] = []
        edit.schedule(after: .seconds(60)) { saved.append("first") }
        edit.schedule(after: .seconds(60)) { saved.append("second") }
        #expect(saved.isEmpty)
        #expect(edit.isPending)

        edit.flush()
        edit.flush()
        #expect(saved == ["second"])
        #expect(!edit.isPending)
    }

    @Test("A pause in typing saves the edit")
    func pause() async throws {
        let edit = PendingEdit()
        var saved = 0
        edit.schedule(after: .milliseconds(10)) { saved += 1 }
        for _ in 0..<6_000 where saved == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(saved == 1)
        edit.flush()
        #expect(saved == 1)
    }

    @Test("A cancelled edit is never saved")
    func cancel() {
        let edit = PendingEdit()
        var saved = 0
        edit.schedule(after: .seconds(60)) { saved += 1 }
        edit.cancel()
        edit.flush()
        #expect(saved == 0)
    }
}
