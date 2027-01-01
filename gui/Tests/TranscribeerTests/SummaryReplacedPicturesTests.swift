import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Renders the summary editor with the banner for a summary that changed
/// while the user edited, with invented text. Runs only when
/// `TRANSCRIBEER_SPEAKER_PICTURES` names an output folder:
///
///     TRANSCRIBEER_SPEAKER_PICTURES=/tmp/pictures swift test --filter SummaryReplacedPicturesTests
@MainActor
@Suite(.enabled(if: SpeakerPicturesFolder.url != nil))
struct SummaryReplacedPicturesTests {
    private static let english = """
    ## Office move
    - The second floor has room for twelve desks.
    - One room stays free for calls, with a screen.

    ## Action items
    - Order the screen this week.
    """

    private static let hebrew = """
    ## מעבר משרד
    - בקומה השנייה יש מקום לשנים עשר שולחנות.
    - חדר אחד נשאר פנוי לשיחות, עם מסך.

    ## משימות
    - להזמין את המסך השבוע.
    """

    @Test("Render the editor with the banner in light and dark, English and Hebrew")
    func renderAll() async throws {
        let folder = try #require(SpeakerPicturesFolder.url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for isHebrew in [false, true] {
            for dark in [false, true] {
                let name = "summary-replaced-\(dark ? "dark" : "light")-\(isHebrew ? "he" : "en")"
                try await render(page(isHebrew ? Self.hebrew : Self.english), dark: dark, folder: folder, name: name)
            }
        }
    }

    private func page(_ text: String) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 14) {
                SummaryFormatBar(
                    controller: SummaryEditorController(),
                    status: .failed(SummarySaveFailure.replaced.message),
                )
                SummaryReplacedBanner(onCopy: {}, onUseText: {}, onDiscard: {})
                SummaryEditorView(text: .constant(text), controller: SummaryEditorController())
                    .frame(height: 200)
            }
            .padding(20)
            .frame(width: 760),
        )
    }

    private func render(_ view: AnyView, dark: Bool, folder: URL, name: String) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .textBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = hosting.appearance
        window.contentView = hosting
        for _ in 0..<6 {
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
        try data.write(to: folder.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }
}
