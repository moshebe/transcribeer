import Foundation
import Testing
@testable import TranscribeerApp

struct AudioPlayerAccessibilityTests {
    @Test(arguments: [
        (0.0, 0.0, "0 seconds of 0 seconds"),
        (0.4, 200.0, "0 seconds of 3 minutes, 20 seconds"),
        (65.9, 180.0, "1 minute, 5 seconds of 3 minutes"),
        (3_725.0, 7_200.0, "1 hour, 2 minutes, 5 seconds of 2 hours"),
        (-3.0, 10.0, "0 seconds of 10 seconds"),
    ])
    func position(current: Double, duration: Double, expected: String) {
        #expect(AudioPlayerView.accessibilityPosition(current: current, duration: duration) == expected)
    }

    @MainActor
    @Test func unreadableFileSetsLoadFailed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bad = dir.appendingPathComponent("audio.m4a")
        try Data("not audio".utf8).write(to: bad)

        let vm = AudioPlayerVM()
        vm.load(url: bad)
        #expect(vm.loadFailed)
        #expect(!vm.hasAudio)

        vm.load(url: dir.appendingPathComponent("missing.m4a"))
        #expect(!vm.loadFailed)
    }
}
