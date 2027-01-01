import Foundation
import Testing
@testable import TranscribeerApp

struct MarkdownEditCommandsTests {
    typealias Commands = MarkdownEditCommands

    /// The text after `edit`, and a check that nothing outside its range moved.
    private func applied(_ edit: Commands.Edit?, to text: String) throws -> String {
        let edit = try #require(edit)
        let source = text as NSString
        let result = source.replacingCharacters(in: edit.range, with: edit.replacement)
        #expect(result.hasPrefix(source.substring(to: edit.range.location)))
        #expect(result.hasSuffix(source.substring(from: NSMaxRange(edit.range))))
        return result
    }

    private func range(of part: String, in text: String) -> NSRange {
        (text as NSString).range(of: part)
    }

    // MARK: - Inline

    @Test("Bold wraps the selection and a second Bold takes it off")
    func boldToggle() throws {
        let text = "Send the file today"
        let wrapped = try applied(Commands.toggle(.bold, in: text, selection: range(of: "file", in: text)), to: text)
        #expect(wrapped == "Send the **file** today")
        let selection = range(of: "file", in: wrapped)
        #expect(try applied(Commands.toggle(.bold, in: wrapped, selection: selection), to: wrapped) == text)
    }

    @Test("With no selection, Italic wraps the word at the caret, Hebrew too")
    func italicWord() throws {
        let text = "לשלוח את הקובץ היום"
        let caret = NSRange(location: range(of: "הקובץ", in: text).location + 2, length: 0)
        #expect(try applied(Commands.toggle(.italic, in: text, selection: caret), to: text) == "לשלוח את _הקובץ_ היום")
    }

    @Test("Link wraps the text and selects the address")
    func link() throws {
        let text = "See the plan"
        let edit = try #require(Commands.link(in: text, selection: range(of: "plan", in: text)))
        let result = try applied(edit, to: text)
        #expect(result == "See the [plan](https://)")
        #expect((result as NSString).substring(with: edit.selection) == "https://")
    }

    // MARK: - Blocks

    @Test("Bullets on three lines, then again to take them off")
    func bullets() throws {
        let text = "One\nTwo\nThree"
        let all = NSRange(location: 0, length: (text as NSString).length)
        let listed = try applied(Commands.setBlock(.bullet, in: text, selection: all), to: text)
        #expect(listed == "- One\n- Two\n- Three")
        let firstLine = NSRange(location: 0, length: 5)
        let back = try applied(Commands.setBlock(.bullet, in: listed, selection: firstLine), to: listed)
        #expect(back == "One\n- Two\n- Three")
    }

    @Test("Numbers count from one, and a heading replaces a list marker")
    func numbersAndHeading() throws {
        let text = "- One\n- Two"
        let all = NSRange(location: 0, length: (text as NSString).length)
        #expect(try applied(Commands.setBlock(.numbered, in: text, selection: all), to: text) == "1. One\n2. Two")
        let caret = NSRange(location: 2, length: 0)
        let heading = try applied(Commands.setBlock(.heading(2), in: text, selection: caret), to: text)
        #expect(heading == "## One\n- Two")
    }

    @Test("A block command leaves table lines as they are")
    func blockSkipsTable() throws {
        let text = "Intro\n| A | B |"
        let all = NSRange(location: 0, length: (text as NSString).length)
        #expect(try applied(Commands.setBlock(.bullet, in: text, selection: all), to: text) == "- Intro\n| A | B |")
    }

    // MARK: - Typing in lists

    @Test("Return goes on with the list", arguments: [
        ("- Alex", "- Alex\n- "),
        ("3. Third", "3. Third\n4. "),
        ("  - [x] Done", "  - [x] Done\n  - [ ] "),
    ])
    func newlineContinues(text: String, expected: String) throws {
        let caret = NSRange(location: (text as NSString).length, length: 0)
        #expect(try applied(Commands.newline(in: text, selection: caret), to: text) == expected)
    }

    @Test("Return in an empty item ends the list")
    func newlineEnds() throws {
        let text = "- Alex\n- "
        let caret = NSRange(location: (text as NSString).length, length: 0)
        #expect(try applied(Commands.newline(in: text, selection: caret), to: text) == "- Alex\n")
    }

    @Test("Return outside a list is a plain line break")
    func newlinePlain() {
        #expect(Commands.newline(in: "Text", selection: NSRange(location: 4, length: 0)) == nil)
    }

    @Test("Tab and Shift-Tab indent a list item")
    func indent() throws {
        let text = "- One\n- Two"
        let caret = NSRange(location: 9, length: 0)
        let indented = try applied(Commands.indent(in: text, selection: caret, outdent: false), to: text)
        #expect(indented == "- One\n  - Two")
        let caret2 = NSRange(location: 11, length: 0)
        #expect(try applied(Commands.indent(in: indented, selection: caret2, outdent: true), to: indented) == text)
    }

    @Test("A click on a task box checks it and clears it")
    func toggleTask() throws {
        let text = "- [ ] Send"
        let checked = try applied(Commands.toggleTask(in: text, at: 3), to: text)
        #expect(checked == "- [x] Send")
        #expect(try applied(Commands.toggleTask(in: checked, at: 3), to: checked) == text)
    }

    // MARK: - Direction marks

    @Test("Direction marks are taken out of typed and pasted text")
    func directionMarks() {
        #expect(Commands.withoutDirectionMarks("\u{200F}דנה\u{200E} and \u{2067}Acme\u{2069}") == "דנה and Acme")
        #expect(Commands.withoutDirectionMarks("plain") == "plain")
    }
}
