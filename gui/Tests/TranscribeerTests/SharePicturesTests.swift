import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Renders the Copy and Share buttons and PDF pages to PNG files for review.
/// Runs only when `TRANSCRIBEER_SHARE_PICTURES` names a folder:
///
///     TRANSCRIBEER_SHARE_PICTURES=/tmp/pictures swift test --filter SharePicturesTests
///
/// The sample text is invented.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TRANSCRIBEER_SHARE_PICTURES"] != nil))
struct SharePicturesTests {
    static let english = """
    ## Summary
    The team agreed on the plan for the **spring release** and the order of the work.

    ## Decisions
    \((1...14).map { "- Decision \($0): move the *review* of part \($0) to the next week." }.joined(separator: "\n"))

    ## Action items
    - [ ] Write the release notes
    - [x] Book the room for the demo
    - [ ] Send the plan to the [project page](https://example.com/plan)

    | Owner | Task | Due |
    |---|---|---|
    | Dana | Draft the notes | Monday |
    | Sam | Check the build | Tuesday |

    \((1...10).map { "Paragraph \($0). The group talked about the next steps and the open questions for the demo." }.joined(separator: "\n\n"))
    """

    static let hebrew = """
    ## סיכום
    הצוות סיכם את התוכנית ל**גרסת האביב** ואת סדר העבודה. את ה-API בודקים קודם.

    ## החלטות
    \((1...14).map { "- החלטה \($0): מעבירים את *הבדיקה* של חלק \($0) לשבוע הבא." }.joined(separator: "\n"))

    ## משימות
    - [ ] לכתוב את הערות הגרסה
    - [x] להזמין חדר להדגמה
    1. לבדוק את ה-Dashboard
    2. לשלוח את התוכנית

    | אחראי | משימה | עד |
    |---|---|---|
    | נועה | טיוטה של ההערות | יום שני |
    | יואב | בדיקת הבנייה | יום שלישי |

    Next steps are in the shared plan.

    \((1...10).map { "פסקה \($0). הקבוצה דיברה על הצעדים הבאים ועל השאלות הפתוחות לקראת ההדגמה." }.joined(separator: "\n\n"))
    """

    @Test("Render PDF pages")
    func renderPDFs() throws {
        let folder = try Self.folder()
        let samples: [(String, ShareDocument)] = [
            ("pdf-summary-english", ShareContent.summary(Self.english, header: ShareContent.header(
                title: "Spring release planning",
                date: "Jan 4, 2027 at 10:00",
                duration: "42 min",
                people: ["Dana", "Sam", "Lee"],
            ))),
            ("pdf-summary-hebrew", ShareContent.summary(Self.hebrew, header: ShareContent.header(
                title: "תכנון גרסת האביב",
                date: "4 בינו׳ 2027, 10:00",
                duration: "42 דק׳",
                people: ["נועה", "יואב", "Dana"],
            ))),
            ("pdf-transcript", ShareContent.transcript(Self.transcript, header: ShareContent.header(
                title: "Weekly sync",
                date: "Jan 5, 2027 at 09:30",
                duration: "12 min",
                people: ["Dana", "נועה"],
            ))),
        ]
        for (name, document) in samples {
            let url = folder.appendingPathComponent("\(name).pdf")
            #expect(SharePDF.write(document, to: url, paperSize: NSSize(width: 595, height: 842)))
            let pdf = try #require(PDFDocument(url: url))
            for index in 0..<min(pdf.pageCount, 2) {
                let page = try #require(pdf.page(at: index))
                let image = page.thumbnail(of: NSSize(width: 1190, height: 1684), for: .mediaBox)
                try Self.writePNG(image, to: folder.appendingPathComponent("\(name)-page\(index + 1).png"))
            }
        }
    }

    static var transcript: [TranscriptLine] {
        let texts = [
            ("Dana", "Good morning. Let us start with the build."),
            ("נועה", "בוקר טוב. הבנייה עברה אתמול בלי שגיאות."),
            ("Dana", "Great. What is left for the demo?"),
            ("נועה", "נשאר לבדוק את ה-Dashboard ולשלוח את התוכנית."),
        ]
        return (0..<60).map { index in
            let (speaker, text) = texts[index % texts.count]
            let start = Double(index * 11)
            return TranscriptLine(id: index, start: start, end: start + 9, speaker: speaker, text: text)
        }
    }

    @Test("Render the tab bar buttons, light and dark")
    func renderButtons() async throws {
        let folder = try Self.folder()
        _ = NSApplication.shared
        for dark in [false, true] {
            let view = HStack(spacing: 12) {
                Picker("", selection: .constant(0)) {
                    Text("Summary").tag(0)
                    Text("Transcript").tag(1)
                    Text("Notes").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                CopyButton(title: "Copy", copy: { false }, choices: [
                    .init(title: "Copy as Markdown") { false },
                    .init(title: "Copy for Slack") { false },
                ])
                ShareButton(items: { [] })
                Button("Summarize Again…") {}
            }
            .padding(12)
            .frame(width: 640)
            try await Self.render(AnyView(view), dark: dark, to: folder.appendingPathComponent(
                "tab-bar-\(dark ? "dark" : "light").png",
            ))
        }
    }

    // MARK: - Helpers

    private static func folder() throws -> URL {
        let path = try #require(ProcessInfo.processInfo.environment["TRANSCRIBEER_SHARE_PICTURES"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func writePNG(_ image: NSImage, to url: URL) throws {
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    private static func render(_ view: AnyView, dark: Bool, to url: URL) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 60),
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
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.contentView = nil
    }
}
