import AppKit
import Foundation
import PDFKit
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Copy, Share and PDF formats, read back from a private pasteboard.
/// The samples are invented.
@MainActor
struct ShareFormatTests {
    static let english = """
    ## Decisions
    - Ship the **beta** on Monday. See [the plan](https://example.com/plan).
    - [ ] Write release notes
    - [x] Book the room

    | Owner | Task |
    |---|---|
    | Dana | Draft <notes> |
    """

    static let hebrew = """
    ## החלטות
    - משחררים את **הבטא** ביום שני.
      - קודם בודקים את ה-API
    1. לכתוב הערות
    2. לבדוק את המסמך
    - [ ] לשלוח סיכום

    | אחראי | משימה |
    |---|---|
    | נועה | טיוטה |
    """

    static let mixed = """
    ## סיכום הפגישה
    הצוות סיכם את הגרסה הבאה של המוצר.

    Next steps are in the shared plan.

    - לבדוק את **Dashboard** לפני יום שני
    """

    private static func board() -> NSPasteboard { NSPasteboard.withUniqueName() }

    private static func copied(_ markdown: String) -> (plain: String, html: String, rtf: NSAttributedString) {
        let pasteboard = board()
        defer { pasteboard.releaseGlobally() }
        #expect(ClipboardCopier.copy(ShareContent.summary(markdown), to: pasteboard))
        let plain = pasteboard.string(forType: .string) ?? ""
        let html = pasteboard.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let rtf = pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        return (plain, html, rtf ?? NSAttributedString())
    }

    private static func style(_ text: NSAttributedString, at location: Int) throws -> NSParagraphStyle {
        try #require(text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)
    }

    private static func hasMarks(_ text: String) -> Bool {
        text.contains(where: ShareDocument.invisibleMarks.contains)
    }

    // MARK: - Plain text

    @Test("Plain text has no Markdown marks, with real bullets, check boxes and links")
    func plainEnglish() {
        let plain = Self.copied(Self.english).plain
        #expect(!plain.contains("##"))
        #expect(!plain.contains("**"))
        #expect(plain.hasPrefix("Decisions\n\n"))
        #expect(plain.contains("• Ship the beta on Monday. See the plan (https://example.com/plan)."))
        #expect(plain.contains("☐ Write release notes"))
        #expect(plain.contains("☑ Book the room"))
        #expect(plain.contains("Owner | Task\nDana | Draft <notes>"))
    }

    @Test("Hebrew plain text has numbers, nested bullets and no invisible marks")
    func plainHebrew() {
        let plain = Self.copied(Self.hebrew).plain
        #expect(!Self.hasMarks(plain))
        #expect(plain.contains("• משחררים את הבטא ביום שני.\n    ◦ קודם בודקים את ה-API"))
        #expect(plain.contains("1. לכתוב הערות\n2. לבדוק את המסמך"))
        #expect(plain.contains("☐ לשלוח סיכום"))
    }

    @Test("Direction marks in the summary never reach the copy")
    func marksAreRemoved() {
        let plain = Self.copied("\u{200F}- **\u{200F}API:** עובד").plain
        #expect(!Self.hasMarks(plain))
        #expect(plain == "• API: עובד")
    }

    @Test("An ordered list keeps its first number")
    func orderedStart() {
        #expect(Self.copied("3. three\n4. four").plain == "3. three\n4. four")
    }

    // MARK: - Slack

    @Test("Slack text uses Slack marks, bullets and readable links")
    func slack() {
        let pasteboard = Self.board()
        defer { pasteboard.releaseGlobally() }
        #expect(ClipboardCopier.copyForSlack(ShareContent.summary(Self.english), to: pasteboard))
        let text = pasteboard.string(forType: .string) ?? ""
        #expect(text.hasPrefix("*Decisions*\n\n"))
        #expect(text.contains("• Ship the *beta* on Monday. See the plan (https://example.com/plan)."))
        #expect(!text.contains("<https"))
        #expect(!text.contains("**"))
        // HTML would win over the marks in Slack's composer.
        #expect(pasteboard.data(forType: .html) == nil)
    }

    @Test("Slack marks touch the words, not the spaces around them")
    func slackMarksHugWords() {
        let runs = [
            ShareRun(text: "a"), ShareRun(text: " b ", style: .bold),
            ShareRun(text: "c "), ShareRun(text: "d", style: .italic),
        ]
        let document = ShareDocument(blocks: [.paragraph(ShareText(runs: runs, direction: .leftToRight))])
        #expect(SharePlainText.render(document, flavor: .slack) == "a *b* c _d_")
    }

    // MARK: - HTML

    @Test("HTML has headings, bold, links, check boxes and an escaped table")
    func htmlEnglish() {
        let html = Self.copied(Self.english).html
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("<h2 dir=\"ltr\""))
        #expect(html.contains("<b>beta</b>"))
        #expect(html.contains("<a href=\"https://example.com/plan\">the plan</a>"))
        #expect(html.contains("☐ Write release notes"))
        #expect(html.contains("<table dir=\"ltr\""))
        #expect(html.contains("Draft &lt;notes&gt;"))
        #expect(!html.contains("<notes>"))
    }

    @Test("Hebrew HTML sets right to left on each block")
    func htmlHebrew() {
        let html = Self.copied(Self.hebrew).html
        #expect(html.contains("<h2 dir=\"rtl\" style=\"direction:rtl;text-align:right\">החלטות</h2>"))
        #expect(html.contains("<ul dir=\"rtl\""))
        #expect(html.contains("<ol dir=\"rtl\""))
        #expect(html.contains("<li dir=\"rtl\""))
        #expect(html.contains("<table dir=\"rtl\""))
        #expect(!html.contains("dir=\"ltr\""))
        #expect(!Self.hasMarks(html))
    }

    @Test("Mixed HTML gives each paragraph its own direction")
    func htmlMixed() {
        let html = Self.copied(Self.mixed).html
        #expect(html.contains("<p dir=\"rtl\" style=\"direction:rtl;text-align:right\">הצוות"))
        #expect(html.contains("<p dir=\"ltr\" style=\"direction:ltr;text-align:left\">Next steps"))
        // A Hebrew item with an English word is still right to left.
        #expect(html.contains("<li dir=\"rtl\""))
    }

    // MARK: - RTF

    @Test("RTF keeps bold, links, lists and a table")
    func rtfEnglish() throws {
        let rtf = Self.copied(Self.english).rtf
        let string = rtf.string as NSString
        let beta = string.range(of: "beta")
        try #require(beta.location != NSNotFound)
        let font = try #require(rtf.attribute(.font, at: beta.location, effectiveRange: nil) as? NSFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))

        let plan = string.range(of: "the plan")
        #expect(rtf.attribute(.link, at: plan.location, effectiveRange: nil) != nil)

        let item = string.range(of: "Ship")
        let itemStyle = try Self.style(rtf, at: item.location)
        #expect(!itemStyle.textLists.isEmpty)
        #expect(itemStyle.baseWritingDirection == .leftToRight)

        let cell = string.range(of: "Dana")
        let cellStyle = try Self.style(rtf, at: cell.location)
        #expect(cellStyle.textBlocks.first is NSTextTableBlock)
        #expect(!string.contains("**"))
    }

    @Test("Hebrew RTF paragraphs are right to left and aligned right")
    func rtfHebrew() throws {
        let rtf = Self.copied(Self.mixed).rtf
        let string = rtf.string as NSString
        for word in ["סיכום הפגישה", "הצוות", "לבדוק"] {
            let range = string.range(of: word)
            try #require(range.location != NSNotFound)
            let style = try Self.style(rtf, at: range.location)
            #expect(style.baseWritingDirection == .rightToLeft, "\(word)")
            #expect(style.alignment == .right, "\(word)")
        }
        let english = string.range(of: "Next steps")
        let style = try Self.style(rtf, at: english.location)
        #expect(style.baseWritingDirection == .leftToRight)
    }

    @Test("A right-to-left table puts its first column on the right")
    func rtfHebrewTable() throws {
        let rtf = Self.copied(Self.hebrew).rtf
        let string = rtf.string as NSString
        let first = string.range(of: "אחראי")
        let style = try Self.style(rtf, at: first.location)
        let block = try #require(style.textBlocks.first as? NSTextTableBlock)
        #expect(block.startingColumn == 1)
    }

    // MARK: - Transcript

    static let lines = [
        TranscriptLine(id: 0, start: 5, end: 8, speaker: "Dana", text: "Hello, everyone."),
        TranscriptLine(id: 1, start: 65, end: 70, speaker: "Dana", text: "שלום לכולם, נתחיל."),
        TranscriptLine(id: 2, start: 71, end: 75, speaker: "נועה", text: "מצוין."),
    ]

    @Test("Transcript copy has speakers and times, or speakers only")
    func transcriptPlain() {
        let pasteboard = Self.board()
        defer { pasteboard.releaseGlobally() }
        ClipboardCopier.copy(ShareContent.transcript(Self.lines), to: pasteboard)
        let withTimes = pasteboard.string(forType: .string) ?? ""
        let expected = "[00:05] Dana: Hello, everyone.\n\n[01:05] Dana: שלום לכולם, נתחיל.\n\n[01:11] נועה: מצוין."
        #expect(withTimes == expected)

        ClipboardCopier.copy(ShareContent.transcript(Self.lines, style: .withoutTimes), to: pasteboard)
        let withoutTimes = pasteboard.string(forType: .string) ?? ""
        #expect(withoutTimes.hasPrefix("Dana: Hello, everyone.\n\nDana: שלום"))
        #expect(!Self.hasMarks(withoutTimes))
    }

    @Test("A Hebrew transcript line is right to left and isolates an English speaker")
    func transcriptDirection() throws {
        let pasteboard = Self.board()
        defer { pasteboard.releaseGlobally() }
        ClipboardCopier.copy(ShareContent.transcript(Self.lines), to: pasteboard)
        let html = pasteboard.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        #expect(html.contains("<p dir=\"ltr\" style=\"direction:ltr;text-align:left\"><span"))
        #expect(html.contains("<bdi><b>Dana</b></bdi>"))
        #expect(html.contains("<b>נועה</b>"))
        #expect(!html.contains("<bdi><b>נועה"))

        let data = try #require(pasteboard.data(forType: .rtf))
        let rtf = try #require(NSAttributedString(rtf: data, documentAttributes: nil))
        let range = (rtf.string as NSString).range(of: "שלום")
        let style = try Self.style(rtf, at: range.location)
        #expect(style.baseWritingDirection == .rightToLeft)
    }

    // MARK: - PDF

    @Test("The PDF has the title, date and people on top, and several pages for a long text")
    func pdf() throws {
        let header = ShareContent.header(
            title: "Weekly planning",
            date: "Jan 4, 2027 at 10:00",
            duration: "32 min",
            people: ["Dana", "Noa", "guest@example.com"],
        )
        #expect(header.lines == ["Jan 4, 2027 at 10:00 · 32 min", "Dana, Noa"])
        let long = (1...120).map { "- Item \($0) of the long list." }.joined(separator: "\n")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sample.pdf")
        let letter = NSSize(width: 612, height: 792)
        #expect(SharePDF.write(ShareContent.summary(long, header: header), to: url, paperSize: letter))
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).size == NSSize(width: 612, height: 792))
        #expect(pdf.pageCount > 1)
        let first = pdf.page(at: 0)?.string ?? ""
        #expect(first.contains("Weekly planning"))
        #expect(first.contains("Dana, Noa"))
        #expect(!first.contains("guest@example.com"))
    }

    @Test("PDF file names have no slash or colon")
    func pdfName() {
        #expect(SharePDF.fileName("Plan 1/2: draft") == "Plan 1-2- draft.pdf")
        #expect(SharePDF.fileName("  ") == "Meeting.pdf")
    }
}
