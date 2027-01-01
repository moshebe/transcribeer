import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct DamagedTimingTests {
    private func makeSession(timing: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("timing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: dir.appendingPathComponent("run.log"))
        if let timing { try Data(timing.utf8).write(to: dir.appendingPathComponent("timing.json")) }
        return dir
    }

    @Test("A damaged timing.json does not stop a transcription, and run.log says so", arguments: [
        "", "{", #"{"micStartEpoch": 1766000000.0}"#, "[1, 2]",
    ])
    func damaged(text: String) throws {
        let dir = try makeSession(timing: text)
        defer { try? FileManager.default.removeItem(at: dir) }
        let timing = TranscriptionService().readTiming(from: dir)
        #expect(timing.micStartEpoch == nil && timing.sysStartEpoch == nil)
        let log = try String(contentsOf: dir.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("timing.json is damaged"))
    }

    @Test("A good file gives its start times; a missing one gives none and no log line")
    func goodAndMissing() throws {
        let good = try makeSession(timing: #"""
        {"micStartEpoch": 10, "sysStartEpoch": 10.25, "sysDeclaredSampleRate": 48000, "sysEffectiveSampleRate": 48000}
        """#)
        defer { try? FileManager.default.removeItem(at: good) }
        #expect(TranscriptionService().readTiming(from: good).sysStartEpoch == 10.25)
        let none = try makeSession(timing: nil)
        defer { try? FileManager.default.removeItem(at: none) }
        #expect(TranscriptionService().readTiming(from: none).micStartEpoch == nil)
        #expect(try String(contentsOf: none.appendingPathComponent("run.log"), encoding: .utf8).isEmpty)
    }
}
