import CaptureCore
import Foundation
import Testing
@testable import TranscribeerApp

private final class WriteFailureNotifierSpy: WriteFailureNotifying {
    var stops = 0
    var unconvertible: [String] = []
    func stopped() { stops += 1 }
    func unconvertible(source: String) { unconvertible.append(source) }
}

@MainActor
private final class Fixture {
    let health = WriteHealthMonitor()
    let notifier = WriteFailureNotifierSpy()
    var now: TimeInterval = 100
    var stops = 0
    var lines: [String] = []
    private(set) var guardian: WriteFailureGuard?

    init() {
        let guardian = WriteFailureGuard(notifier: notifier, now: { [weak self] in self?.now ?? 0 })
        guardian.onStop = { [weak self] in self?.stops += 1 }
        guardian.log = { [weak self] line in self?.lines.append(line) }
        guardian.watch(health.snapshot)
        self.guardian = guardian
    }

    func fail(_ message: String = "The volume was removed", source: String = "mic") {
        health.recordFailure(message, source: source, at: now)
    }

    /// Fail every 0.1 s for `seconds`, as a lost drive does, checking once a second.
    func failContinuously(for seconds: TimeInterval, source: String = "mic") {
        for step in 1...Int(seconds * 10) {
            fail(source: source)
            now += 0.1
            if step.isMultiple(of: 10) { guardian?.tick() }
        }
    }

    func advance(_ seconds: TimeInterval) {
        now += seconds
        guardian?.tick()
    }
}

@MainActor
struct WriteFailureGuardTests {
    @Test("One failed write followed by silence does not stop the recording")
    func singleFailureThenSilence() {
        let fixture = Fixture()
        fixture.fail()
        // The mic restarts after a device change and sends nothing for a while.
        for _ in 0..<10 { fixture.advance(1) }
        #expect(fixture.stops == 0)
        #expect(fixture.notifier.stops == 0)
    }

    @Test("A few failures spread over 5 s do not stop the recording")
    func sparseFailures() {
        let fixture = Fixture()
        for _ in 0..<6 {
            fixture.fail()
            fixture.advance(1)
        }
        #expect(fixture.stops == 0)
    }

    @Test("Five seconds of continuous failures stop once, notify once, and log the cause")
    func sustainedFailure() {
        let fixture = Fixture()
        fixture.failContinuously(for: 4)
        #expect(fixture.stops == 0)
        fixture.failContinuously(for: 2)
        #expect(fixture.notifier.stops == 1)
        #expect(fixture.stops >= 1)
        #expect(fixture.lines.count == 1)
        #expect(fixture.lines.first?.contains("The volume was removed") == true)
    }

    @Test("A failure just before Stop sends no notification")
    func failureBeforeStop() {
        let fixture = Fixture()
        fixture.failContinuously(for: 3)
        // The user presses Stop: the recorder disarms the monitor, then mixes.
        fixture.health.disarm()
        for _ in 0..<10 { fixture.advance(1) }
        #expect(fixture.notifier.stops == 0)
        #expect(fixture.stops == 0)
    }

    @Test("A source that cannot be converted warns once and does not stop the recording")
    func unconvertibleWarns() {
        let fixture = Fixture()
        fixture.health.recordConversionFailure("cannot convert 24000 Hz to 48000 Hz", source: "mic")
        for _ in 0..<10 {
            fixture.health.recordSuccess(source: "system")
            fixture.advance(1)
        }
        #expect(fixture.notifier.unconvertible == ["mic"])
        #expect(fixture.stops == 0)
        #expect(fixture.lines.count == 1)
    }

    @Test("A lost drive still stops while a source cannot be converted")
    func lostDriveStopsWithUnconvertible() {
        let fixture = Fixture()
        fixture.health.recordConversionFailure("cannot convert", source: "mic")
        fixture.failContinuously(for: 6, source: "system")
        #expect(fixture.notifier.stops == 1)
    }

    @Test("After stop() nothing happens")
    func stopResets() {
        let fixture = Fixture()
        fixture.failContinuously(for: 3)
        fixture.guardian?.stop()
        fixture.failContinuously(for: 6)
        #expect(fixture.stops == 0)
        #expect(fixture.notifier.stops == 0)
    }

    @Test("The stop notification says why and how to recover")
    func notificationText() {
        let request = NotificationManager.writeFailureStoppedRequest()
        #expect(request.content.title.contains("stopped"))
        #expect(request.content.body.contains("could not save"))
        #expect(request.content.body.contains("connect it and open Transcribeer again"))
        #expect(!request.content.body.contains("is kept"))
    }

    @Test("The conversion warning names the source and says the recording continues")
    func unconvertibleText() {
        let request = NotificationManager.unconvertibleSourceRequest(WriteHealthMonitor.micSource)
        #expect(request.content.title.contains("microphone"))
        #expect(request.content.body.contains("recording continues"))
    }
}
