import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

struct MarkdownEditorAnalysisTests {
    private func kinds(_ text: String) -> [MarkdownEditorAnalysis.LineKind] {
        MarkdownEditorAnalysis.analyze(text).lines.map(\.kind)
    }

    private func directions(_ text: String) -> [String] {
        MarkdownEditorAnalysis.analyze(text).lines.map { $0.direction == .rightToLeft ? "R" : "L" }
    }

    @Test("Each line gets its Markdown kind")
    func lineKinds() {
        let text = """
        # Title
        Text
        - item
          - nested
        1. first
        - [ ] open
        - [x] done
        > quote
        ---
        | A | B |
        ```
        - not a list
        ```

        """
        #expect(kinds(text) == [
            .heading(level: 1), .paragraph, .bullet, .bullet, .numbered, .task(checked: false), .task(checked: true),
            .quote, .rule, .table, .fence, .code, .fence, .blank,
        ])
    }

    @Test("The prefix covers the marker, and the task box is found")
    func prefixAndBox() throws {
        let text = "  - [x] Send the file"
        let line = try #require(MarkdownEditorAnalysis.analyze(text).lines.first)
        #expect((text as NSString).substring(with: line.prefixRange) == "  - [x] ")
        #expect((text as NSString).substring(with: try #require(line.taskBoxRange)) == "[x]")
    }

    @Test("Each paragraph has the direction of its own text, as in the summary view")
    func paragraphDirections() {
        let text = "The launch stays on the 19th.\n\nהבאג ייסגר עד יום רביעי.\nשורה שנייה"
        // A blank line has no letters: it takes the direction of the summary.
        #expect(directions(text) == ["L", "R", "R", "R"])
    }

    @Test("A list item and its nested lines share one direction")
    func listItemGroup() {
        let text = "- דנה: לעדכן את השקופית\n  - to Acme\n- Alex: send the file"
        #expect(directions(text) == ["R", "R", "L"])
    }

    @Test("In a Hebrew summary, a Hebrew line that starts with English stays right to left")
    func hebrewWithEnglishStart() {
        let text = "הצוות החליט לדחות את ההשקה בשבוע.\n\n**API:** הבדיקה מול הסביבה תסתיים השבוע."
        #expect(directions(text) == ["R", "R", "R"])
    }

    @Test("The direction follows the typing: a new Hebrew paragraph turns right to left")
    func directionWhileTyping() {
        let before = "Notes\n\nה"
        let after = "Notes\n\nהבאג ייסגר"
        #expect(directions(before).last == "R")
        #expect(directions(after).last == "R")
        #expect(directions("Notes\n\nThe bug").last == "L")
    }

    @Test("A table is locked as one range of whole lines")
    func lockedTable() {
        let text = "Intro\n| A | B |\n|---|---|\n| 1 | 2 |\nAfter"
        let locked = MarkdownEditorAnalysis.analyze(text).lockedRanges
        #expect(locked.map { (text as NSString).substring(with: $0) } == ["| A | B |\n|---|---|\n| 1 | 2 |"])
    }

    @Test("An edit inside or at the edge of a table touches it; an edit outside does not", arguments: [
        (6, 0, true), (10, 3, true), (35, 0, true), (3, 5, true), (0, 5, false), (36, 2, false), (5, 0, false),
    ])
    func touchesLocked(location: Int, length: Int, expected: Bool) {
        let text = "Intro\n| A | B |\n|---|---|\n| 1 | 2 |\nAfter"
        let locked = MarkdownEditorAnalysis.analyze(text).lockedRanges
        let range = NSRange(location: location, length: length)
        #expect(MarkdownEditorAnalysis.touchesLockedPart(range, locked: locked) == expected)
    }

    @Test("Inline styles: bold, italic, code, link, strikethrough")
    func inlineSpans() {
        let text = "Some **bold**, _italic_, `co**de**`, [link](https://example.com) and ~~old~~."
        let spans = MarkdownEditorAnalysis.analyze(text).spans.filter { $0.style != .syntax }
        let found = spans.map { "\($0.style):" + (text as NSString).substring(with: $0.range) }
        #expect(Set(found) == [
            "bold:bold", "italic:italic", "code:co**de**", "linkText:link",
            "linkAddress:https://example.com", "strike:old",
        ])
    }

    @Test("Analysis never changes the text: it only reads ranges")
    func rangesInsideText() {
        let text = "# כותרת\n- **API:** בדיקה\n| a |\n"
        let result = MarkdownEditorAnalysis.analyze(text)
        let length = (text as NSString).length
        #expect(result.lines.allSatisfy { NSMaxRange($0.range) <= length })
        #expect(result.spans.allSatisfy { NSMaxRange($0.range) <= length })
    }
}
