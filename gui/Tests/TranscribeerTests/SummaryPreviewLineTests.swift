import Testing
@testable import TranscribeerApp

struct SummaryPreviewLineTests {
    @Test("The preview is the first content line without Markdown marks", arguments: [
        ("# Summary\n\nThe team agreed.", "The team agreed."),
        ("## סיכום\n- **API:** הממשק מוכן.", "API: הממשק מוכן."),
        ("1. [ ] Send `config.toml` to [Dana](https://example.com/a)", "Send config.toml to Dana"),
        ("> *Note:* the date moved", "Note: the date moved"),
        ("---\n2027 starts with 2 * 3 * 4 items", "2027 starts with 2 * 3 * 4 items"),
        ("| Topic | Owner |\n|---|---|\n\nAfter the table.", "After the table."),
        ("## Only a heading", "Only a heading"),
    ])
    func preview(markdown: String, expected: String) {
        #expect(SummaryPreviewLine.make(from: markdown) == expected)
    }

    @Test("A summary with no text has no preview", arguments: ["", "\n\n", "---\n***"])
    func empty(markdown: String) {
        #expect(SummaryPreviewLine.make(from: markdown) == nil)
    }
}
