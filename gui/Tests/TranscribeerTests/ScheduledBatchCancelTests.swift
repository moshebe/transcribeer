import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct ScheduledBatchCancelTests {
    @Test("Turning the schedule off takes the waiting sessions of the batch out of the queue", .timeLimit(.minutes(10)))
    func cancelEmptiesTheQueue() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        for name in ["a", "b"] {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([0]).write(to: dir.appendingPathComponent("audio.m4a"))
            SessionManager.setRecordingTimes(dir, startedAt: yesterday, endedAt: nil)
        }
        var config = AppConfig()
        config.sessionsDir = root.path
        config.scheduledTranscriptionEnabled = false
        let runner = PipelineRunner()
        let service = ScheduledTranscriptionService()
        service.start(runner: runner) { config }
        defer { service.stop() }

        // A schedule that is already requested and never comes: no job starts.
        runner.isScheduleRequested = true

        let batch = Task { await service.runBatch(referenceDate: now, config: config) }
        while runner.jobs.count < 2 { await Task.yield() }
        batch.cancel()
        await batch.value

        #expect(runner.jobs.isEmpty)
        #expect(service.lastRunDate == nil)
    }
}
