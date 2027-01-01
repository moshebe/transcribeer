import AppKit
import Testing
@testable import TranscribeerApp

/// The glyph rules of the summary editor: which marks are hidden, drawn as
/// "•" or as a check box, and how they follow the caret. The text storage
/// never changes.
@MainActor
struct MarkdownDisplayRulesTests {
    typealias Rules = MarkdownDisplayRules
    typealias Host = SummaryTextViewTests.Host

    private static let english = "## Title\nSome **bold** and [plan](https://example.com).\n- item\n- [ ] task"
    private static let hebrew = "## כותרת\nטקסט **מודגש** ו-[תוכנית](https://example.com).\n- פריט\n- [x] משימה"

    /// "action:text" for each rule, in order.
    private func rules(_ text: String, caret: Int) -> [String] {
        let analysis = MarkdownEditorAnalysis.analyze(text)
        let active = Rules.activeLines(analysis.lines, selection: NSRange(location: caret, length: 0))
        return Rules.rules(analysis, source: text as NSString, active: active).map { rule in
            "\(rule.action):" + (text as NSString).substring(with: rule.range)
        }
    }

    @Test("Outside the caret line: heading and emphasis marks and link brackets and address are hidden",
          arguments: [english, hebrew])
    func hiddenOutsideCaretLine(text: String) {
        let found = rules(text, caret: 0)
        // Line 0 holds the caret: its "## " shows.
        #expect(!found.contains("hide:## "))
        #expect(found.contains("hide:**"))
        #expect(found.contains("hide:["))
        #expect(found.contains("hide:]("))
        #expect(found.contains("hide:https://example.com"))
        #expect(found.contains("hide:)"))
        #expect(found.contains("bullet:-"))
    }

    @Test("A task box is a check box, and its list mark is hidden")
    func taskBox() {
        #expect(rules(Self.english, caret: 0).suffix(3) == ["hide:- [", "box(checked: false): ", "hide:]"])
        #expect(rules(Self.hebrew, caret: 0).suffix(3) == ["hide:- [", "box(checked: true):x", "hide:]"])
    }

    @Test("The line with the caret shows all its marks", arguments: [english, hebrew])
    func caretLineShowsMarks(text: String) {
        let heading = rules(text, caret: 0)
        let lastLine = rules(text, caret: (text as NSString).length)
        #expect(lastLine.contains("hide:## "))
        #expect(!lastLine.contains { $0.hasPrefix("box") })
        #expect(heading.contains { $0.hasPrefix("box") })
    }

    @Test("A selection over two lines shows the marks of both")
    func selectionShowsLines() {
        let text = Self.english
        let analysis = MarkdownEditorAnalysis.analyze(text)
        let selection = NSRange(location: 3, length: 10)
        #expect(Rules.activeLines(analysis.lines, selection: selection) == [0, 1])
    }

    @Test("A bare address, numbered marks, tables and code stay as they are")
    func untouchedParts() {
        let text = "See https://example.com now\n1. One\n| a | b |\n```\n**x**\n```\nend"
        let found = rules(text, caret: (text as NSString).length)
        #expect(found.isEmpty)
    }

    // MARK: - Glyphs in the text view

    private func glyphIsHidden(_ host: Host, at index: Int) throws -> Bool {
        let layout = try #require(host.textView.layoutManager)
        layout.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: (host.text as NSString).length))
        // A hidden mark is a control glyph with no width, or a null glyph for
        // a bracket (see `SummaryLayoutManager`).
        let property = layout.propertyForGlyph(at: layout.glyphIndexForCharacter(at: index))
        return property == .controlCharacter || property == .null
    }

    private static let longTasks = [
        "Intro\n\n- [x] Alex sends the new plan file to every team before the review on Friday morning\nend",
        "פתיחה\n\n- [x] דנה שולחת את קובץ התוכנית החדש לכל הצוותים לפני הסקירה של יום שישי בבוקר\nסוף",
    ]

    @Test("Hidden marks at a line start stay on their line; task text lines up with its wrapped line",
          arguments: longTasks)
    func hiddenMarksStayOnTheirLine(text: String) throws {
        let host = Host(text)
        host.textView.setSelectedRange(NSRange(location: 0, length: 0))
        let layout = try #require(host.textView.layoutManager)
        let container = try #require(host.textView.textContainer)
        container.widthTracksTextView = false
        container.size = NSSize(width: 300, height: 10000)
        layout.ensureLayout(for: container)
        let source = text as NSString
        let task = source.range(of: "- [")
        var first = NSRange()
        let taskGlyph = layout.glyphIndexForCharacter(at: task.location)
        _ = layout.lineFragmentRect(forGlyphAt: taskGlyph, effectiveRange: &first)
        let lineStart = source.lineRange(for: NSRange(location: task.location, length: 0)).location
        #expect(layout.characterRange(forGlyphRange: first, actualGlyphRange: nil).location == lineStart)
        for offset in [0, 1, 2, 4] {
            #expect(try glyphIsHidden(host, at: task.location + offset), "offset \(offset)")
        }

        // The caret before the first word and before the first word of the
        // wrapped line stand at the same place.
        let body = task.location + 6
        let wrapped = layout.characterIndexForGlyph(at: NSMaxRange(first))
        #expect(wrapped < NSMaxRange(source.lineRange(for: NSRange(location: body, length: 0))))
        let bodyCaret = try caretX(layout, container, at: body)
        let wrappedCaret = try caretX(layout, container, at: wrapped)
        #expect(abs(bodyCaret - wrappedCaret) < 1, "first line \(bodyCaret), wrapped line \(wrappedCaret)")
    }

    private func caretX(_ layout: NSLayoutManager, _ container: NSTextContainer, at index: Int) throws -> CGFloat {
        var count = 0
        let caret = NSRange(location: index, length: 0)
        let rects = try #require(layout.rectArray(
            forCharacterRange: caret,
            withinSelectedCharacterRange: caret,
            in: container,
            rectCount: &count,
        ))
        try #require(count > 0)
        return rects[0].minX
    }

    @Test("Glyphs follow the caret; the storage stays the file", arguments: [english, hebrew])
    func glyphsFollowCaret(text: String) throws {
        let host = Host(text)
        let source = text as NSString
        let bold = source.range(of: "**").location
        // Caret at the end, in the task line.
        #expect(try glyphIsHidden(host, at: 0))
        #expect(try glyphIsHidden(host, at: bold))
        let dash = source.range(of: "- ").location
        let layout = try #require(host.textView.layoutManager)
        let font = try #require(host.textView.textStorage?.attribute(.font, at: dash, effectiveRange: nil) as? NSFont)
        var bullet = CGGlyph(0)
        var character = Array("\u{2022}".utf16)
        _ = CTFontGetGlyphsForCharacters(font as CTFont, &character, &bullet, 1)
        #expect(layout.cgGlyph(at: layout.glyphIndexForCharacter(at: dash)) == bullet)

        host.textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(try !glyphIsHidden(host, at: 0))
        #expect(try glyphIsHidden(host, at: bold))
        #expect(host.textView.string == text)
    }

    @Test("The caret moves over the line break into a line whose marks then show", arguments: [english, hebrew])
    func caretMovesOverHiddenMarks(text: String) throws {
        let host = Host(text)
        let source = text as NSString
        let headingEnd = source.range(of: "\n").location
        host.textView.setSelectedRange(NSRange(location: headingEnd, length: 0))
        #expect(try !glyphIsHidden(host, at: 0))

        // Forward: into the next line, over no hidden character.
        host.textView.moveForward(nil)
        #expect(host.textView.selectedRange() == NSRange(location: headingEnd + 1, length: 0))
        #expect(try glyphIsHidden(host, at: 0))
        let bold = source.range(of: "**").location
        #expect(try !glyphIsHidden(host, at: bold))

        // Back: the heading marks show again.
        host.textView.moveBackward(nil)
        #expect(host.textView.selectedRange() == NSRange(location: headingEnd, length: 0))
        #expect(try !glyphIsHidden(host, at: 0))
        #expect(try glyphIsHidden(host, at: bold))

        // Down and up go line by line.
        host.textView.moveDown(nil)
        let second = source.lineRange(for: NSRange(location: headingEnd + 1, length: 0))
        #expect(NSLocationInRange(host.textView.selectedRange().location, second)
            || host.textView.selectedRange().location == NSMaxRange(second) - 1)
        #expect(try !glyphIsHidden(host, at: bold))
        host.textView.moveUp(nil)
        #expect(host.textView.selectedRange().location <= headingEnd)
        #expect(try !glyphIsHidden(host, at: 0))
        #expect(host.textView.string == text)
    }

    @Test("Delete at the start of a line joins it to the line above without losing a mark")
    func deleteJoinsLines() {
        let text = "First line\n**Bold** next"
        let host = Host(text)
        host.textView.setSelectedRange(NSRange(location: 11, length: 0))
        host.textView.deleteBackward(nil)
        #expect(host.text == "First line**Bold** next")
    }

    @Test("Copy gives the Markdown text, marks included")
    func copyKeepsMarks() {
        let host = Host(Self.english)
        host.textView.setSelectedRange(NSRange(location: 0, length: (Self.english as NSString).length))
        let board = NSPasteboard(name: NSPasteboard.Name("transcribeer-copy-\(UUID().uuidString)"))
        let types = host.textView.writablePasteboardTypes
        #expect(host.textView.writeSelection(to: board, types: types), "\(types)")
        #expect(board.string(forType: .string) == Self.english)
        board.releaseGlobally()
    }
}
