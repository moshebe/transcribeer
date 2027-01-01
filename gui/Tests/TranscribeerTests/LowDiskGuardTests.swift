import Foundation
import Testing
@testable import TranscribeerApp

// MARK: - Policy

struct DiskSpacePolicyTests {
    typealias Decision = DiskSpacePolicy.Decision

    static let thresholdCases: [(Int64?, Decision)] = [
        (nil, .ok),
        (500_000_000_000, .ok),
        (2_000_000_000, .ok),
        (1_999_999_999, .warn),
        (500_000_000, .warn),
        (499_999_999, .stop),
        (0, .stop),
        (-1, .stop),
    ]

    @Test("Thresholds: warn under 2 GB, stop under 500 MB, nil is ok", arguments: thresholdCases)
    func thresholds(freeBytes: Int64?, expected: Decision) {
        #expect(DiskSpacePolicy.decide(freeBytes: freeBytes) == expected)
    }

    @Test("Recording rate comes from the writer settings: two 48 kHz Int16 sidecars plus the 128 kbit/s mix")
    func recordingRate() {
        #expect(DiskSpacePolicy.captureBytesPerSecond == 192_000)
        #expect(DiskSpacePolicy.mixBytesPerSecond == 16_000)
        #expect(DiskSpacePolicy.recordingBytesPerSecond == 208_000)
    }

    /// One minute at the measured rate.
    static let minute: Int64 = 208_000 * 60
    static let minutesCases: [(Int64, Int64, Int)] = [
        (2_000_000_000, 208_000, 120),
        (500_000_000 + minute * 30, 208_000, 30),
        (500_000_000 + minute - 1, 208_000, 0),
        (500_000_000, 208_000, 0),
        (100_000_000, 208_000, 0),
        (506_000_000, 100_000, 1),
        (2_000_000_000, 0, 0),
    ]

    @Test("Minutes left count only the space above the stop threshold", arguments: minutesCases)
    func minutesLeft(freeBytes: Int64, bytesPerSecond: Int64, expected: Int) {
        #expect(DiskSpacePolicy.minutesLeft(freeBytes: freeBytes, bytesPerSecond: bytesPerSecond) == expected)
    }

    @Test("Minutes left defaults to the measured recording rate")
    func minutesLeftDefaultRate() {
        #expect(DiskSpacePolicy.minutesLeft(freeBytes: 2_000_000_000) == 120)
    }

    @Test("Free space reads the volume of a real folder")
    func freeBytesReadsVolume() throws {
        let free = try #require(DiskSpacePolicy.freeBytes(at: FileManager.default.temporaryDirectory))
        #expect(free > 0)
    }

    @Test("A false 0 from the important-usage value does not stop a recording", arguments: [
        (Int64?(0), Int?(80_000_000_000), Int64?(80_000_000_000)),
        (Int64?(0), Int?(0), Int64?(0)),
        (Int64?(0), Int?.none, Int64?.none),
        (Int64?.none, Int?(5_000_000_000), Int64?(5_000_000_000)),
        (Int64?.none, Int?.none, Int64?.none),
        (Int64?(90_000_000_000), Int?(80_000_000_000), Int64?(90_000_000_000)),
    ])
    func reconcileFalseZero(important: Int64?, plain: Int?, expected: Int64?) {
        let free = DiskSpacePolicy.reconcile(important: important, plain: plain)
        #expect(free == expected)
        if let plain, plain > 0 {
            #expect(DiskSpacePolicy.decide(freeBytes: free) != .stop)
        }
    }

    static let bodyCases: [(Int, String)] = [
        (0, "Low disk space: less than a minute of recording left."),
        (1, "Low disk space: about 1 minute of recording left."),
        (42, "Low disk space: about 42 minutes of recording left."),
    ]

    @Test("Notification body names the minutes left", arguments: bodyCases)
    func body(minutes: Int, expected: String) {
        #expect(NotificationManager.lowDiskBody(minutesLeft: minutes) == expected)
    }
}

// MARK: - Notify-once state

struct LowDiskAlertsTests {
    typealias Decision = DiskSpacePolicy.Decision
    typealias Action = LowDiskAlerts.Action

    private func run(_ decisions: [Decision], preflightFirst: Bool = false) -> [Action?] {
        var alerts = LowDiskAlerts()
        return decisions.enumerated().map { index, decision in
            alerts.update(decision, isPreflight: preflightFirst && index == 0)
        }
    }

    @Test("ok → warn → warn → stop warns once, then stops once")
    func warnOnceThenStop() {
        #expect(run([.ok, .warn, .warn, .stop, .stop]) == [nil, .warn, nil, .stop, nil])
    }

    @Test("Space freed and lost again does not warn twice")
    func noSecondWarning() {
        #expect(run([.warn, .ok, .warn]) == [.warn, nil, nil])
    }

    @Test("Stop without a warning first still stops")
    func stopWithoutWarning() {
        #expect(run([.ok, .stop]) == [nil, .stop])
    }

    @Test("Preflight below the stop threshold only warns; the next check stops")
    func preflightNeverStops() {
        #expect(run([.stop, .stop, .stop], preflightFirst: true) == [.warn, .stop, nil])
    }
}

// MARK: - Guard

private final class RecordingNotifier: LowDiskNotifying {
    var events: [String] = []
    func warn(minutesLeft: Int) { events.append("warn:\(minutesLeft)") }
    func stopped() { events.append("stopped") }
}

/// Free space a test changes between checks.
private final class FreeSpace: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64?
    init(_ value: Int64?) { self.value = value }
    func set(_ newValue: Int64?) { lock.withLock { value = newValue } }
    func read() -> Int64? { lock.withLock { value } }
}

@MainActor
struct LowDiskGuardTests {
    private func makeGuard(_ free: FreeSpace) -> (LowDiskGuard, RecordingNotifier, () -> Int) {
        let notifier = RecordingNotifier()
        let guardian = LowDiskGuard(notifier: notifier)
        var stops = 0
        guardian.onStop = { stops += 1 }
        guardian.watch { free.read() }
        return (guardian, notifier, { stops })
    }

    @Test("Plenty of space: no notification, no stop")
    func plentyOfSpace() async {
        let free = FreeSpace(50_000_000_000)
        let (guardian, notifier, stops) = makeGuard(free)
        await guardian.check()
        await guardian.check()
        #expect(notifier.events.isEmpty)
        #expect(stops() == 0)
    }

    @Test("Preflight warns with minutes left and does not stop")
    func preflightWarns() async {
        let free = FreeSpace(1_000_000_000)
        let (guardian, notifier, stops) = makeGuard(free)
        await guardian.check()
        #expect(notifier.events == ["warn:\(DiskSpacePolicy.minutesLeft(freeBytes: 1_000_000_000))"])
        #expect(stops() == 0)
    }

    @Test("Preflight below the stop threshold warns but does not block the start")
    func preflightDoesNotBlock() async {
        let free = FreeSpace(100_000_000)
        let (guardian, notifier, stops) = makeGuard(free)
        await guardian.check()
        #expect(notifier.events == ["warn:0"])
        #expect(stops() == 0)
    }

    @Test("ok → warn → warn → stop: one warning, one stop notice, stop asked on each low check")
    func sequence() async {
        let free = FreeSpace(10_000_000_000)
        let (guardian, notifier, stops) = makeGuard(free)
        await guardian.check()
        free.set(1_500_000_000)
        await guardian.check()
        await guardian.check()
        free.set(400_000_000)
        await guardian.check()
        await guardian.check()
        let minutes = DiskSpacePolicy.minutesLeft(freeBytes: 1_500_000_000)
        #expect(notifier.events == ["warn:\(minutes)", "stopped"])
        #expect(stops() == 2)
    }

    @Test("Unknown free space never warns or stops")
    func unknownVolume() async {
        let free = FreeSpace(nil)
        let (guardian, notifier, stops) = makeGuard(free)
        await guardian.check()
        await guardian.check()
        #expect(notifier.events.isEmpty)
        #expect(stops() == 0)
    }

    @Test("After stop() a check does nothing, and a new recording warns again")
    func stopResets() async {
        let free = FreeSpace(1_000_000_000)
        let (guardian, notifier, _) = makeGuard(free)
        await guardian.check()
        guardian.stop()
        await guardian.check()
        #expect(notifier.events.count == 1)
        guardian.watch { free.read() }
        await guardian.check()
        #expect(notifier.events.count == 2)
    }
}
