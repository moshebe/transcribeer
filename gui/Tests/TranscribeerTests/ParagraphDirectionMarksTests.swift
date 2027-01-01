import MarkdownUI
import SwiftUI
import Testing
@testable import TranscribeerApp

struct ParagraphDirectionMarksTests {
    /// The marks as `<R>` and `<L>`, so a failure is easy to read.
    private func marked(_ markdown: String, _ direction: LayoutDirection = .rightToLeft) -> String {
        ParagraphDirectionMarks.marked(markdown, direction: direction)
            .replacingOccurrences(of: ParagraphDirectionMarks.rightToLeftMark, with: "<R>")
            .replacingOccurrences(of: ParagraphDirectionMarks.leftToRightMark, with: "<L>")
    }

    @Test("A Hebrew list item that starts with English gets a right-to-left mark", arguments: [
        ("- **API:** הממשק מוכן.", "- **<R>API:** הממשק מוכן."),
        ("- `config.toml` משתנה.", "- <R>`config.toml` משתנה."),
        ("- [Design doc](https://example.com) החדש.", "- <R>[Design doc](https://example.com) החדש."),
        ("2. QA יבדוק את הגרסה.", "2. <R>QA יבדוק את הגרסה."),
        ("- [ ] Review של המסמך.", "- [ ] <R>Review של המסמך."),
        ("> Note: ההחלטה ביום שישי.", "> <R>Note: ההחלטה ביום שישי."),
        ("## Roadmap לשנה הבאה", "## <R>Roadmap לשנה הבאה"),
        ("2027 Beta תתחיל.", "<R>2027 Beta תתחיל."),
    ])
    func rightToLeftMark(input: String, expected: String) {
        #expect(marked(input) == expected)
    }

    @Test("Text that already starts in the block's direction does not change", arguments: [
        "- דנה תשלח את המסמך.",
        "1. לבדוק את ה-API.",
        "2027 תהיה שנה עמוסה.",
        "- 300",
    ])
    func noMarkNeeded(input: String) {
        #expect(marked(input) == input)
    }

    @Test("An English block does not change, except a paragraph that starts with Hebrew")
    func englishBlock() {
        let text = "The team agreed.\n\n- Alex sends the file.\n- **דנה** reviews the page."
        let expected = "The team agreed.\n\n- Alex sends the file.\n- **<L>דנה** reviews the page."
        #expect(marked(text, .leftToRight) == expected)
    }

    @Test("Nested items and soft line breaks: one mark at each paragraph start")
    func nestedAndSoftBreaks() {
        let text = "- Cloud קודם\n  Sync אחרי שבירה רכה.\n  - Sync בין הצוותים.\n- Beta קודם  \nQA אחרי שבירה קשה."
        let expected = "- <R>Cloud קודם\n  Sync אחרי שבירה רכה.\n  - <R>Sync בין הצוותים.\n"
            + "- <R>Beta קודם  \n<R>QA אחרי שבירה קשה."
        #expect(marked(text) == expected)
    }

    @Test("Table cells get marks; code, delimiter rows and breaks stay as they are")
    func tablesAndCode() {
        let text = "| נושא | אחראי |\n|---|---|\n| Release notes לשבוע | יוסי |\n\n```\nlet x = 1\n```\n\n---"
        #expect(marked(text) == """
        | נושא | אחראי |
        |---|---|
        | <R>Release notes לשבוע | יוסי |

        ```
        let x = 1
        ```

        ---
        """)
    }

    @Test("The marks do not change how the Markdown is read")
    func sameStructure() {
        let text = """
        ## Roadmap לשנה הבאה
        - **"API"** הממשק מוכן.
        - _Beta_ תתחיל.
          1. QA יבדוק.
        - [x] Review הסתיים.

        > Note: ההחלטה ביום שישי.

        | נושא | אחראי |
        |---|---|
        | Release notes | יוסי |
        """
        #expect(MarkdownContent(markedWithoutMarks(text)).renderMarkdown() == MarkdownContent(text).renderMarkdown())
    }

    /// Parses the marked text, then takes the marks out of the result, so only
    /// the structure is compared.
    private func markedWithoutMarks(_ text: String) -> String {
        MarkdownContent(ParagraphDirectionMarks.marked(text, direction: .rightToLeft)).renderMarkdown()
            .replacingOccurrences(of: ParagraphDirectionMarks.rightToLeftMark, with: "")
    }

    @Test("A right-to-left list number has the full stop on the side of the text")
    func listNumber() {
        #expect(ParagraphDirectionMarks.listNumber(3, direction: .rightToLeft) == "\u{200F}3.")
        #expect(ParagraphDirectionMarks.listNumber(3, direction: .leftToRight) == "3.")
    }

    @Test("A Hebrew transcript line that starts with English after an English name gets a mark", arguments: [
        ("You", "API מוכן לבדיקה?", LayoutDirection.rightToLeft, "\u{200F}\u{2068}You\u{2069}: "),
        ("You", "מצוין, נתקדם.", LayoutDirection.rightToLeft, "\u{2068}You\u{2069}: "),
        ("יוסי", "API מוכן.", LayoutDirection.rightToLeft, "יוסי: "),
        ("Alex", "The API is ready.", LayoutDirection.leftToRight, "Alex: "),
        ("יוסי", "שלום is the greeting we use.", LayoutDirection.leftToRight, "\u{200E}\u{2068}יוסי\u{2069}: "),
    ])
    func speakerPrefix(speaker: String, text: String, direction: LayoutDirection, expected: String) {
        #expect(ParagraphDirectionMarks.speakerPrefix(speaker, text: text, direction: direction) == expected)
    }
}
