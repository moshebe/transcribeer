import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Renders the audio player with the split button on and off (a job runs on
/// the meeting) to PNG files for review. Runs only when
/// `TRANSCRIBEER_SPLIT_PICTURES` names a folder:
///
///     TRANSCRIBEER_SPLIT_PICTURES=/tmp/pictures swift test --filter SplitPicturesTests
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TRANSCRIBEER_SPLIT_PICTURES"] != nil))
struct SplitPicturesTests {
    @Test("Render the player with the split button on and off")
    func renderPlayer() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["TRANSCRIBEER_SPLIT_PICTURES"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("split-picture-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        try AudioFixtures.writeTone(to: audio, seconds: 95)
        _ = NSApplication.shared

        for (name, busy, dark, rtl) in [
            ("split-on-light", false, false, false),
            ("split-off-busy-light", true, false, false),
            ("split-off-busy-dark", true, true, false),
            ("split-off-busy-hebrew-dark", true, true, true),
        ] {
            let vm = AudioPlayerVM()
            vm.load(url: audio)
            try await Task.sleep(for: .milliseconds(600))
            let view = AudioPlayerView(audioURL: audio, vm: vm, onSplit: { _ in }, isSessionBusy: busy)
                .frame(width: 620)
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            let url = folder.appendingPathComponent("\(name).png")
            try await render(AnyView(view), dark: dark, at: 41, vm: vm, to: url)
        }
    }

    /// The player loads its file when it appears: the playhead is set after that.
    private func render(
        _ view: AnyView,
        dark: Bool,
        at time: TimeInterval,
        vm: AudioPlayerVM,
        to url: URL,
    ) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .textBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 60),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = hosting.appearance
        window.contentView = hosting
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        vm.currentTime = time
        let size = hosting.fittingSize
        window.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.contentView = nil
    }
}
