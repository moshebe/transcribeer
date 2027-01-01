import CaptureCore
import Foundation
import Testing
@testable import TranscribeerApp

private final class WriteFailureNotifierSpy: WriteFailureNotifying {
    var stops = 0
    func stopped() { stops += 1 }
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

    func fail(_ message: String = "The volume was removed") {
        health.recordFailure(message, source: "mic", at: now)
    }

    func advance(_ seconds: TimeInterval) {
        now += seconds
        guardian?.tick()
    }
}

@MainActor
struct WriteFailureGuardTests {
    @Test("One failed write does not stop the recording")
    func singleFailure() {
        let fixture = Fixture()
        fixture.fail()
        fixture.advance(1)
        fixture.health.recordSuccess(source: "mic")
        fixture.advance(10)
        #expect(fixture.stops == 0)
        #expect(fixture.notifier.stops == 0)
    }

    @Test("Five seconds of failed writes stop once, notify once, and log the cause")
    func sustainedFailure() {
        let fixture = Fixture()
        fixture.fail()
        fixture.advance(4)
        #expect(fixture.stops == 0)
        fixture.advance(1)
        fixture.advance(1)
        #expect(fixture.notifier.stops == 1)
        #expect(fixture.stops == 2, "stop is asked again on each check, as the low disk guard does")
        #expect(fixture.lines.count == 1)
        #expect(fixture.lines.first?.contains("The volume was removed") == true)
    }

    @Test("After stop() nothing happens")
    func stopResets() {
        let fixture = Fixture()
        fixture.fail()
        fixture.guardian?.stop()
        fixture.advance(10)
        #expect(fixture.stops == 0)
        #expect(fixture.notifier.stops == 0)
    }

    @Test("The notification says why the recording stopped")
    func notificationText() {
        let request = NotificationManager.writeFailureStoppedRequest()
        #expect(request.content.title.contains("stopped"))
        #expect(request.content.body.contains("could not save"))
    }
}
