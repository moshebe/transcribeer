import Foundation

/// How the summary editor draws the Markdown marks. The text storage is the
/// file and never changes; these rules only change the glyphs.
///
/// In a line that holds the caret or the selection, every mark shows (dim).
/// In every other line the marks are hidden: heading marks, emphasis marks,
/// backticks, and the brackets and address of a link. A `-`, `*` or `+`
/// list mark is drawn as "•". A task box (`[ ]`, `[x]`) is drawn as a check
/// box, and the list mark before it and the brackets are hidden. Tables, code blocks and
/// numbered list marks stay as they are.
enum MarkdownDisplayRules {
    enum Action: Equatable {
        /// No glyph: the character takes no space and is not drawn.
        case hide
        /// The list mark is drawn as "•".
        case bullet
        /// A wide blank glyph under a check box that the editor draws. It
        /// goes on the character inside the box (the space or the `x`): the
        /// brackets are hidden, because a right-to-left line draws a mirrored
        /// bracket from the character, not from the replaced glyph.
        case box(checked: Bool)
    }

    struct Rule: Equatable {
        let range: NSRange
        let action: Action
    }

    /// Lines that hold the caret or touch the selection.
    static func activeLines(_ lines: [MarkdownEditorAnalysis.Line], selection: NSRange) -> Set<Int> {
        var result = Set<Int>()
        for (index, line) in lines.enumerated() {
            let start = line.range.location
            let end = NSMaxRange(line.range)
            let touches = selection.length == 0
                ? selection.location >= start && selection.location <= end
                : start < NSMaxRange(selection) && end >= selection.location
            if touches { result.insert(index) }
        }
        return result
    }

    static func rules(_ analysis: MarkdownEditorAnalysis.Result, source: NSString, active: Set<Int>) -> [Rule] {
        let lines = analysis.lines
        var rules: [Rule] = []
        for (index, line) in lines.enumerated() where !active.contains(index) {
            rules.append(contentsOf: prefixRules(line, source: source))
        }
        for span in analysis.spans where hides(span.style) {
            guard let index = lineIndex(of: span.range.location, in: lines), !active.contains(index) else { continue }
            rules.append(Rule(range: span.range, action: .hide))
        }
        return rules.sorted { $0.range.location < $1.range.location }
    }

    /// One action for each character, for the glyph generator.
    static func actionsByCharacter(_ rules: [Rule]) -> [Int: Action] {
        var result: [Int: Action] = [:]
        for rule in rules {
            for index in rule.range.location..<NSMaxRange(rule.range) {
                result[index] = rule.action
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func hides(_ style: MarkdownEditorAnalysis.InlineStyle) -> Bool {
        style == .syntax || style == .linkTarget
    }

    private static func prefixRules(_ line: MarkdownEditorAnalysis.Line, source: NSString) -> [Rule] {
        let prefix = line.prefixRange
        guard prefix.length > 0 else { return [] }
        switch line.kind {
        case .heading:
            return [Rule(range: prefix, action: .hide)]
        case .bullet:
            guard let mark = markIndex(in: prefix, source: source) else { return [] }
            return [Rule(range: NSRange(location: mark, length: 1), action: .bullet)]
        case .task(let checked):
            guard let mark = markIndex(in: prefix, source: source), let box = line.taskBoxRange else { return [] }
            return [
                Rule(range: NSRange(location: mark, length: box.location - mark + 1), action: .hide),
                Rule(range: NSRange(location: box.location + 1, length: 1), action: .box(checked: checked)),
                Rule(range: NSRange(location: box.location + 2, length: 1), action: .hide),
            ]
        default:
            return []
        }
    }

    /// The `-`, `*` or `+` after the indent and any quote marks.
    private static func markIndex(in prefix: NSRange, source: NSString) -> Int? {
        let marks = Set<unichar>(["-", "*", "+"].map { ($0 as NSString).character(at: 0) })
        for index in prefix.location..<NSMaxRange(prefix) where marks.contains(source.character(at: index)) {
            return index
        }
        return nil
    }

    private static func lineIndex(of location: Int, in lines: [MarkdownEditorAnalysis.Line]) -> Int? {
        var low = 0
        var high = lines.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = lines[mid].range
            if location < range.location {
                high = mid - 1
            } else if location > NSMaxRange(range) {
                low = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }
}
