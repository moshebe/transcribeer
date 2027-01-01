import CaptureCore
import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct LiveLevelMonitorTests {
    @Test("The meter maps -60...0 dBFS to 0...1", arguments: [
        (Float(0), 0.0),
        (Float(1), 1.0),
        (Float(0.001), 0.0), // -60 dBFS
        (Float(0.0316228), 0.5), // -30 dBFS
        (Float(2), 1.0),
    ])
    func meterScale(peak: Float, expected: Double) {
        #expect(abs(LiveLevelMonitor.meter(forPeak: peak) - expected) < 0.001)
    }

    @Test("A good peak shows good, and the status holds through a short pause")
    func goodHolds() {
        let monitor = LiveLevelMonitor()
        monitor.update(.init(micPeak: 0.3, systemPeak: 0), now: 10, elapsed: 0.1)
        #expect(monitor.mic.status == .good)
        #expect(monitor.system.status == .quiet)

        monitor.update(.init(micPeak: 0, systemPeak: 0), now: 12, elapsed: 0.1)
        #expect(monitor.mic.status == .good)

        monitor.update(.init(micPeak: 0, systemPeak: 0), now: 13.5, elapsed: 0.1)
        #expect(monitor.mic.status == .quiet)
    }

    @Test("The meter rises at once and falls slowly")
    func meterFalls() {
        let monitor = LiveLevelMonitor()
        monitor.update(.init(micPeak: 1, systemPeak: 0), now: 1, elapsed: 0.1)
        #expect(monitor.mic.meter == 1)

        monitor.update(.init(micPeak: 0, systemPeak: 0), now: 1.1, elapsed: 0.1)
        #expect(abs(monitor.mic.meter - 0.85) < 0.0001)

        monitor.update(.init(micPeak: 0, systemPeak: 0), now: 3, elapsed: 2)
        #expect(monitor.mic.meter == 0)
    }

    @Test("A silent source from the watcher shows no sound")
    func silentSource() {
        let monitor = LiveLevelMonitor()
        monitor.update(.init(silent: [.systemAudio]), now: 1, elapsed: 0.1)
        #expect(monitor.system.status == .silent)
        #expect(monitor.mic.status == .quiet)
    }

    @Test("Audio that cannot be saved wins over every other status")
    func notSaved() {
        let monitor = LiveLevelMonitor()
        let health = WriteHealth(
            failures: [WriteHealthMonitor.micSource: WriteFailureRun(firstAt: 0, lastAt: 1, count: 3, lastError: "x")],
            unconvertible: [WriteHealthMonitor.systemSource: "format"],
        )
        let reading = LiveLevelMonitor.Reading(micPeak: 0.5, systemPeak: 0.5, silent: [.microphone], health: health)
        monitor.update(reading, now: 1, elapsed: 0.1)
        #expect(monitor.mic.status == .notSaved)
        #expect(monitor.system.status == .notSaved)
    }

    @Test("run reads fake capture levels until cancelled")
    func runReadsCapture() async throws {
        let capture = LiveCapture(
            mic: SignalActivityMonitor(),
            system: SignalActivityMonitor(),
            writeHealth: WriteHealthMonitor(),
        )
        let monitor = LiveLevelMonitor()
        let task = Task { @MainActor in
            await monitor.run(capture: capture, silent: { [.systemAudio] }, interval: .milliseconds(10))
        }
        // Up to 60 s: the main actor is busy while the whole suite runs.
        for _ in 0..<6_000 where monitor.system.status != .silent { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await task.value
        #expect(monitor.system.status == .silent)
    }
}
