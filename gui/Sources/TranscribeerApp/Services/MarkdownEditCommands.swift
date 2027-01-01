import Foundation

/// The format commands of the summary editor as pure text changes. Each one
/// returns one replacement and the selection after it, so the editor applies
/// it as one step that Undo takes back. Nothing outside the replaced range
/// changes.
enum MarkdownEditCommands {
    struct Edit: Equatable {
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    enum Inline: String {
        case bold = "**"
        case italic = "_"
    }

    enum Block: Equatable {
        case body
        case heading(Int)
        case bullet
        case numbered
        case task
    }

    // MARK: - Inline

    /// Wraps the selection in `**` or `_`, or removes the marks when it is
    /// already wrapped. With no selection, it wraps the word at the caret,
    /// or puts an empty pair around the caret.
    static func toggle(_ style: Inline, in text: String, selection: NSRange) -> Edit {
        let source = text as NSString
        let mark = style.rawValue
        let markLength = (mark as NSString).length
        var target = selection.length == 0 ? word(at: selection.location, in: source) : selection
        target = trimmedWhitespace(target, in: source)
        let before = NSRange(location: target.location - markLength, length: markLength)
        let after = NSRange(location: NSMaxRange(target), length: markLength)
        let inner = source.substring(with: target)
        if before.location >= 0, NSMaxRange(after) <= source.length,
           source.substring(with: before) == mark, source.substring(with: after) == mark {
            let whole = NSUnionRange(before, after)
            let caret = selection.length == 0 ? selection.location - markLength : target.location - markLength
            return Edit(range: whole, replacement: inner, selection: NSRange(
                location: caret, length: selection.length == 0 ? 0 : target.length,
            ))
        }
        if inner.hasPrefix(mark), inner.hasSuffix(mark), target.length >= markLength * 2 {
            let stripped = String(inner.dropFirst(mark.count).dropLast(mark.count))
            return Edit(range: target, replacement: stripped, selection: NSRange(
                location: target.location, length: (stripped as NSString).length,
            ))
        }
        let caret = selection.length == 0
            ? NSRange(location: selection.location + markLength, length: 0)
            : NSRange(location: target.location + markLength, length: target.length)
        return Edit(range: target, replacement: mark + inner + mark, selection: caret)
    }

    /// `[text](https://)` around the selection, with the address selected.
    /// With no selection, the link text is selected, so the user types it.
    static func link(in text: String, selection: NSRange) -> Edit {
        let source = text as NSString
        let target = trimmedWhitespace(selection, in: source)
        let label = source.substring(with: target)
        let address = "https://"
        if label.isEmpty {
            let placeholder = "link"
            return Edit(
                range: target,
                replacement: "[\(placeholder)](\(address))",
                selection: NSRange(location: target.location + 1, length: (placeholder as NSString).length),
            )
        }
        let labelLength = (label as NSString).length
        return Edit(
            range: target,
            replacement: "[\(label)](\(address))",
            selection: NSRange(location: target.location + labelLength + 3, length: (address as NSString).length),
        )
    }

    // MARK: - Blocks

    /// Sets the block style of every line the selection touches. When all
    /// of them have that style already, they go back to body text. Tables
    /// and code blocks stay as they are.
    static func setBlock(_ block: Block, in text: String, selection: NSRange) -> Edit? {
        let source = text as NSString
        let analysis = MarkdownEditorAnalysis.analyze(text)
        let lineRange = source.lineRange(for: selection)
        let lines = analysis.lines.filter { line in
            NSLocationInRange(line.range.location, lineRange) || line.range.location == lineRange.location
        }
        let editable = lines.filter { isEditableBlock($0.kind) }
        guard let first = lines.first, let last = lines.last, !editable.isEmpty else { return nil }
        let turnOff = block != .body && editable.allSatisfy { matches($0.kind, block) }
        let target = turnOff ? .body : block
        var number = 1
        var output: [String] = []
        for line in lines {
            let lineText = source.substring(with: line.range)
            guard isEditableBlock(line.kind) else {
                output.append(lineText)
                continue
            }
            let indent = String(lineText.prefix { $0 == " " || $0 == "\t" })
            let body = source.substring(with: NSRange(
                location: NSMaxRange(line.prefixRange),
                length: NSMaxRange(line.range) - NSMaxRange(line.prefixRange),
            ))
            output.append(indent + prefix(for: target, number: number) + body)
            number += 1
        }
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let replacement = output.joined(separator: "\n")
        let caret = selection.length == 0 && lines.count == 1
            ? NSRange(location: range.location + (replacement as NSString).length, length: 0)
            : NSRange(location: range.location, length: (replacement as NSString).length)
        return Edit(range: range, replacement: replacement, selection: caret)
    }

    // MARK: - Typing in lists

    /// Return in a list item starts the next item. Return in an empty item
    /// ends the list. `nil` when the caret is not in a list item.
    static func newline(in text: String, selection: NSRange) -> Edit? {
        let source = text as NSString
        guard selection.length == 0, let line = line(at: selection.location, in: text),
              line.kind.isListItem, selection.location >= NSMaxRange(line.prefixRange)
        else { return nil }
        let prefixText = source.substring(with: line.prefixRange)
        let isEmpty = NSMaxRange(line.prefixRange) == NSMaxRange(line.range)
        if isEmpty {
            return Edit(range: line.prefixRange, replacement: "", selection: NSRange(
                location: line.prefixRange.location, length: 0,
            ))
        }
        let next = nextPrefix(prefixText, kind: line.kind)
        let insert = "\n" + next
        return Edit(range: selection, replacement: insert, selection: NSRange(
            location: selection.location + (insert as NSString).length, length: 0,
        ))
    }

    /// Tab indents a list item by two spaces; Shift-Tab takes them away.
    static func indent(in text: String, selection: NSRange, outdent: Bool) -> Edit? {
        guard let line = line(at: selection.location, in: text), line.kind.isListItem else { return nil }
        let source = text as NSString
        let lineText = source.substring(with: line.range)
        if outdent {
            let spaces = min(2, lineText.prefix { $0 == " " }.count)
            guard spaces > 0 else { return nil }
            return Edit(
                range: NSRange(location: line.range.location, length: spaces),
                replacement: "",
                selection: NSRange(location: max(line.range.location, selection.location - spaces),
                                   length: selection.length),
            )
        }
        return Edit(
            range: NSRange(location: line.range.location, length: 0),
            replacement: "  ",
            selection: NSRange(location: selection.location + 2, length: selection.length),
        )
    }

    /// Checks or clears the task box at `location`.
    static func toggleTask(in text: String, at location: Int) -> Edit? {
        guard let line = line(at: location, in: text), case .task(let checked) = line.kind,
              let box = line.taskBoxRange
        else { return nil }
        return Edit(range: box, replacement: checked ? "[ ]" : "[x]", selection: NSRange(location: location, length: 0))
    }

    // MARK: - Direction marks

    /// Invisible marks that only set the text direction. The editor sets the
    /// direction with paragraph attributes, so these never go into the file
    /// from typed or pasted text.
    private static let directionMarks: Set<UInt32> = Set(
        [0x061C, 0x200E, 0x200F] + Array(0x202A...0x202E) + Array(0x2066...0x2069),
    )

    static func withoutDirectionMarks(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { directionMarks.contains($0.value) }) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !directionMarks.contains($0.value) })
        return String(scalars)
    }

    // MARK: - Helpers

    static func line(at location: Int, in text: String) -> MarkdownEditorAnalysis.Line? {
        MarkdownEditorAnalysis.analyze(text).lines.first { line in
            location >= line.range.location && location <= NSMaxRange(line.range)
        }
    }

    private static func isEditableBlock(_ kind: MarkdownEditorAnalysis.LineKind) -> Bool {
        switch kind {
        case .table, .code, .fence, .rule: false
        default: true
        }
    }

    private static func matches(_ kind: MarkdownEditorAnalysis.LineKind, _ block: Block) -> Bool {
        switch (kind, block) {
        case let (.heading(level), .heading(wanted)): level == wanted
        case (.bullet, .bullet), (.numbered, .numbered), (.task, .task): true
        case (.paragraph, .body), (.blank, .body): true
        default: false
        }
    }

    private static func prefix(for block: Block, number: Int) -> String {
        switch block {
        case .body: ""
        case .heading(let level): String(repeating: "#", count: max(1, min(level, 6))) + " "
        case .bullet: "- "
        case .numbered: "\(number). "
        case .task: "- [ ] "
        }
    }

    /// The marker of the next list item: the same bullet, the next number,
    /// or an open task box.
    private static func nextPrefix(_ prefix: String, kind: MarkdownEditorAnalysis.LineKind) -> String {
        switch kind {
        case .numbered:
            guard let range = prefix.range(of: #"\d+"#, options: .regularExpression),
                  let number = Int(prefix[range])
            else { return prefix }
            return prefix.replacingCharacters(in: range, with: String(number + 1))
        case .task:
            return prefix.replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
        default:
            return prefix
        }
    }

    private static func word(at location: Int, in source: NSString) -> NSRange {
        let letters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-'"))
        func isWordChar(_ index: Int) -> Bool {
            guard index >= 0, index < source.length,
                  let scalar = UnicodeScalar(source.character(at: index)) else { return false }
            return letters.contains(scalar)
        }
        var start = location
        var end = location
        while isWordChar(start - 1) { start -= 1 }
        while isWordChar(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func trimmedWhitespace(_ range: NSRange, in source: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        let spaces = CharacterSet.whitespacesAndNewlines
        func isSpace(_ index: Int) -> Bool {
            UnicodeScalar(source.character(at: index)).map(spaces.contains) ?? false
        }
        while start < end, isSpace(start) { start += 1 }
        while end > start, isSpace(end - 1) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }
}
