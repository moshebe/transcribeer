import SwiftUI
import Testing
@testable import TranscribeerApp

struct SummaryBlocksTests {
    private func summary(_ markdown: String) -> [String] {
        SummaryBlocks.split(markdown).map { ($0.direction == .rightToLeft ? "R " : "L ") + $0.text }
    }

    @Test("Each paragraph has the direction of its own text")
    func paragraphs() {
        #expect(summary("The launch stays on the 19th. דנה owns the page.\n\nהבאג ייסגר עד יום רביעי.") == [
            "L The launch stays on the 19th. דנה owns the page.",
            "R הבאג ייסגר עד יום רביעי.",
        ])
    }

    @Test("In a Hebrew summary, a Hebrew line with many English terms stays right to left")
    func englishTermsInHebrew() {
        let text = "הצוות החליט לדחות את ההשקה בשבוע.\n\nמעבר ל-PagerDuty Advanced Event Orchestration"
        #expect(summary(text).map { $0.prefix(1) } == ["R", "R"])
    }

    @Test("One Hebrew name does not turn an English summary around")
    func hebrewNameInEnglish() {
        #expect(summary("# Notes\n\nDana and דנה met.\n\nAll good.").map { $0.prefix(1) } == ["L", "L", "L"])
    }

    @Test("The address of a link does not change the direction", arguments: [
        "- הצוות סיים.\n- [Design doc](https://example.com/a/long/address/of/a/page) נמצא בתיקייה.",
        "- הצוות סיים.\n- המסמך: https://example.com/a/long/address/of/a/page",
    ])
    func linkAddress(markdown: String) {
        #expect(SummaryBlocks.split(markdown).map(\.direction) == [.rightToLeft])
    }

    @Test("A list splits only where the direction changes, and keeps its nested lines")
    func lists() {
        let text = "- Alex: send the file\n  - to Acme\n- Yossi: close the bug\n- דנה: לעדכן את השקופית"
        #expect(summary(text) == [
            "L - Alex: send the file\n  - to Acme\n- Yossi: close the bug",
            "R - דנה: לעדכן את השקופית",
        ])
    }

    @Test("A heading, a paragraph and a list with no blank line between them are separate blocks")
    func noBlankLines() {
        #expect(summary("## Next\nSteps:\n1. One\n2. Two") == ["L ## Next", "L Steps:", "L 1. One\n2. Two"])
    }

    @Test("A numbered list that changes direction goes on counting")
    func splitNumbers() {
        #expect(summary("1. One\n1. Two\n1. שלוש") == ["L 1. One\n2. Two", "R 3. שלוש"])
    }

    @Test("A wrapped line that starts with a year is not a list")
    func yearInParagraph() {
        #expect(summary("The plan is from\n2026. Then it changed.") == ["L The plan is from\n2026. Then it changed."])
    }

    @Test("Code fences and tables stay whole")
    func wholeBlocks() {
        let fence = "```\n- not a list\n\n# not a heading\n```"
        let table = "| A | B |\n|---|---|\n| 1 | 2 |"
        #expect(summary(fence + "\n\n" + table) == ["L " + fence, "L " + table])
    }

    @Test("Splitting loses no line", arguments: [
        "", "\n\n", "text", "- a\n\n- b\n\nafter", "```\nopen fence", "> quote\n> more\n\n---\n\nend",
    ])
    func keepsEveryLine(markdown: String) {
        let lines = { (text: String) in
            text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        }
        #expect(SummaryBlocks.split(markdown).flatMap { lines($0.text) } == lines(markdown))
    }
}
