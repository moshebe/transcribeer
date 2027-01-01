import AppKit
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Draws the recording page with fake levels into PNG files, for a person to
/// look at. Runs only when `RECORDING_PICTURES_DIR` is set:
/// `RECORDING_PICTURES_DIR=/tmp/pictures swift test --filter RecordingPagePictures`
@MainActor
struct RecordingPagePictures {
    private static let folder = ProcessInfo.processInfo.environment["RECORDING_PICTURES_DIR"]

    private struct Variant {
        var name: String
        var dark = false
        var width: CGFloat = 1000
        var title = "Weekly planning with the design team"
        var notes = "Ask about the launch date\nCheck the budget for the new screens"
        var mic = SourceLevel(meter: 0.62, status: .good)
        var system = SourceLevel(meter: 0.41, status: .good)
        var stopped = false
        var appName: String? = "Zoom"
    }

    private static let variants: [Variant] = [
        Variant(name: "recording-light"),
        Variant(name: "recording-dark", dark: true),
        Variant(
            name: "recording-silent-other-side",
            system: SourceLevel(meter: 0, status: .silent),
        ),
        Variant(
            name: "recording-not-saved-dark",
            dark: true,
            mic: SourceLevel(meter: 0.5, status: .notSaved),
            system: SourceLevel(meter: 0.05, status: .quiet),
        ),
        Variant(name: "recording-saving", notes: "", stopped: true, appName: nil),
        Variant(
            name: "recording-hebrew-text",
            title: "סקירת מוצר עם הצוות",
            notes: "לשאול על תאריך ההשקה\nNext: send the deck to the team",
        ),
        Variant(
            name: "recording-narrow-dark",
            dark: true,
            width: 560,
            mic: SourceLevel(meter: 0.2, status: .quiet),
        ),
    ]

    @Test("Draw the recording page", .enabled(if: folder != nil))
    func draw() throws {
        let folder = try #require(Self.folder)
        let url = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for variant in Self.variants {
            try render(variant, to: url.appendingPathComponent("\(variant.name).png"))
        }
    }

    private func render(_ variant: Variant, to file: URL) throws {
        let start = Date().addingTimeInterval(-767)
        var config = AppConfig()
        config.transcriptionBackend = "openai"
        config.llmBackend = "claude_subscription"
        let page = RecordingPage(
            startedAt: start,
            stoppedAt: variant.stopped ? start.addingTimeInterval(767) : nil,
            title: .constant(variant.title),
            notes: .constant(variant.notes),
            mic: variant.mic,
            system: variant.system,
            micDevice: "MacBook Pro Microphone",
            appName: variant.appName,
            plan: RecordingPageText.plan(config: config),
            isLive: false,
            onStop: {},
            onDiscard: {},
            onCommitTitle: {},
            onOpenAudioSettings: {},
            onOpenPrivacySettings: {},
            onChangePlan: {},
        )
        .frame(width: variant.width, height: 720)
        .background(Color(nsColor: .windowBackgroundColor))

        let host = NSHostingView(rootView: page)
        host.frame = NSRect(x: 0, y: 0, width: variant.width, height: 720)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false,
        )
        window.appearance = NSAppearance(named: variant.dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()

        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: file)
    }
}
