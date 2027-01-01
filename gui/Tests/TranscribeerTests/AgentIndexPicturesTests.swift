import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Renders the meeting index switch of Settings → Integrations to PNG files
/// for review. Runs only when `TRANSCRIBEER_INDEX_PICTURES` names a folder:
///
///     TRANSCRIBEER_INDEX_PICTURES=/tmp/pictures swift test --filter AgentIndexPicturesTests
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TRANSCRIBEER_INDEX_PICTURES"] != nil))
struct AgentIndexPicturesTests {
    @Test("Render the switch on and off, light and dark")
    func renderAll() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["TRANSCRIBEER_INDEX_PICTURES"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for dark in [false, true] {
            for enabled in [true, false] {
                var config = AppConfig()
                config.integrations.agentIndexEnabled = enabled
                let view = Form {
                    AgentIndexSettingsSection(config: .constant(config), save: {})
                }
                .formStyle(.grouped)
                .frame(width: 560)
                let name = "agent-index-\(enabled ? "on" : "off")-\(dark ? "dark" : "light")"
                try await render(AnyView(view), dark: dark, to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }

    private func render(_ view: AnyView, dark: Bool, to url: URL) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = hosting.appearance
        window.contentView = hosting
        for _ in 0..<4 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        let size = hosting.fittingSize
        window.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
        window.contentView = nil
    }
}
