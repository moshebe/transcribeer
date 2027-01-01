import Foundation
import SwiftUI

/// Reads the Markdown source of a summary for the editor: the kind and
/// direction of each line, the inline styles, and the parts that must not
/// change. The editor keeps the source as it is and only adds attributes, so
/// text the user does not touch stays byte for byte the same.
///
/// All ranges are UTF-16 ranges (`NSString`), as `NSTextView` uses.
enum MarkdownEditorAnalysis {
    enum LineKind: Equatable {
        case blank
        case paragraph
        case heading(level: Int)
        case bullet
        case numbered
        case task(checked: Bool)
        case quote
        case rule
        /// A ```` ``` ```` or `~~~` line that opens or closes a code block.
        case fence
        case code
        case table

        var isListItem: Bool {
            switch self {
            case .bullet, .numbered, .task: true
            default: false
            }
        }
    }

    struct Line: Equatable {
        /// The line without its line break.
        let range: NSRange
        let kind: LineKind
        /// Indent, quote marks, list marker, task box and heading marks.
        let prefixRange: NSRange
        /// The task box (`[ ]` or `[x]`), for a task item.
        var taskBoxRange: NSRange?
        var direction: LayoutDirection = .leftToRight
    }

    enum InlineStyle: Equatable {
        case bold, italic, boldItalic, strike, code, linkText, linkAddress
        /// The address inside `[text](address)`. A bare address is `.linkAddress`.
        case linkTarget
        /// Markup characters, such as `**`, `[`, `](` and `)`.
        case syntax
    }

    struct Span: Equatable {
        let range: NSRange
        let style: InlineStyle
    }

    struct Result: Equatable {
        let lines: [Line]
        let spans: [Span]
        /// Parts the editor shows as they are and does not let the user
        /// change: tables. Each range covers whole lines, without the last
        /// line break.
        let lockedRanges: [NSRange]
        let isRightToLeft: Bool
    }

    static func analyze(_ text: String) -> Result {
        let source = text as NSString
        var lines = classify(source)
        let isRTL = SummaryBlocks.isMostlyRightToLeft(text)
        assignDirections(&lines, source: source, isRTLDocument: isRTL)
        let spans = lines.flatMap { line -> [Span] in
            switch line.kind {
            case .paragraph, .heading, .bullet, .numbered, .task, .quote:
                let body = NSRange(location: NSMaxRange(line.prefixRange), length: NSMaxRange(line.range)
                    - NSMaxRange(line.prefixRange))
                return MarkdownInlineParser.spans(in: source, range: body)
            default:
                return []
            }
        }
        return Result(lines: lines, spans: spans, lockedRanges: lockedRanges(lines), isRightToLeft: isRTL)
    }

    /// True when an edit of `range` would change a locked part. An insert at
    /// the very start or end of a table counts: it would join the table row.
    static func touchesLockedPart(_ range: NSRange, locked: [NSRange]) -> Bool {
        locked.contains { lockedRange in
            if range.length == 0 {
                return range.location >= lockedRange.location && range.location <= NSMaxRange(lockedRange)
            }
            return NSIntersectionRange(range, lockedRange).length > 0
                || (range.location < lockedRange.location && NSMaxRange(range) > NSMaxRange(lockedRange))
        }
    }

    // MARK: - Lines

    private static func classify(_ source: NSString) -> [Line] {
        var lines: [Line] = []
        var fence: String?
        var location = 0
        repeat {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            let text = source.substring(with: range)
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let empty = NSRange(location: location, length: 0)
            if let open = fence {
                let closes = trimmed.hasPrefix(open)
                if closes { fence = nil }
                lines.append(Line(range: range, kind: closes ? .fence : .code, prefixRange: empty))
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                lines.append(Line(range: range, kind: .fence, prefixRange: empty))
            } else {
                lines.append(line(text, range: range))
            }
            location = end
        } while location < source.length
        // After a last line break, the caret is on one more empty line.
        if let last = lines.last, NSMaxRange(last.range) < source.length {
            let end = NSRange(location: source.length, length: 0)
            lines.append(Line(range: end, kind: fence == nil ? .blank : .code, prefixRange: end))
        }
        return lines
    }

    private static let prefixPattern =
        #"^\s*(?:>\s?)*(?:(#{1,6})(?=\s|$)|([-*+])\s+(\[[ xX]\](?=\s|$))?|(\d{1,9})[.)](?=\s|$))?\s*"#

    private static func line(_ text: String, range: NSRange) -> Line {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let empty = NSRange(location: range.location, length: 0)
        if trimmed.isEmpty { return Line(range: range, kind: .blank, prefixRange: empty) }
        if trimmed.hasPrefix("|") { return Line(range: range, kind: .table, prefixRange: empty) }
        if trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
            return Line(range: range, kind: .rule, prefixRange: range)
        }
        let ns = text as NSString
        guard let regex = try? NSRegularExpression(pattern: prefixPattern),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
        else { return Line(range: range, kind: .paragraph, prefixRange: empty) }
        let prefix = NSRange(location: range.location + match.range.location, length: match.range.length)
        let found = { (group: Int) in match.range(at: group).location != NSNotFound }
        var kind: LineKind = ns.substring(with: match.range).contains(">") ? .quote : .paragraph
        var box: NSRange?
        if found(1) {
            kind = .heading(level: match.range(at: 1).length)
        } else if found(3) {
            let boxText = ns.substring(with: match.range(at: 3))
            kind = .task(checked: boxText != "[ ]")
            box = NSRange(location: range.location + match.range(at: 3).location, length: 3)
        } else if found(2) {
            kind = .bullet
        } else if found(4) {
            kind = .numbered
        }
        return Line(range: range, kind: kind, prefixRange: prefix, taskBoxRange: box)
    }

    // MARK: - Direction

    /// Lines that the summary view shows as one block get one direction: a
    /// paragraph, a top-level list item with its nested lines, a table, a
    /// code block. Same rule as `SummaryBlocks`.
    private static func assignDirections(_ lines: inout [Line], source: NSString, isRTLDocument: Bool) {
        let fallback: LayoutDirection = isRTLDocument ? .rightToLeft : .leftToRight
        var index = 0
        while index < lines.count {
            let group = blockEnd(from: index, in: lines, source: source)
            let text = lines[index..<group].map { source.substring(with: $0.range) }.joined(separator: "\n")
            let hasLetters = text.contains(where: \.isLetter)
            let direction = hasLetters ? SummaryBlocks.direction(of: text, isRTLDocument: isRTLDocument) : fallback
            for line in index..<group {
                lines[line].direction = direction
            }
            index = group
        }
    }

    /// One past the last line of the block that starts at `start`.
    private static func blockEnd(from start: Int, in lines: [Line], source: NSString) -> Int {
        let first = lines[start]
        var end = start + 1
        switch first.kind {
        case .blank, .heading, .rule:
            return end
        case .fence, .code:
            while end < lines.count, lines[end - 1].kind != .fence || end - 1 == start {
                end += 1
            }
            return end
        case .table:
            while end < lines.count, lines[end].kind == .table { end += 1 }
            return end
        case .bullet, .numbered, .task:
            let base = indent(of: first, in: source)
            while end < lines.count, continuesItem(lines[end], base: base, source: source) { end += 1 }
            return end
        case .paragraph, .quote:
            while end < lines.count, lines[end].kind == first.kind { end += 1 }
            return end
        }
    }

    private static func continuesItem(_ line: Line, base: Int, source: NSString) -> Bool {
        switch line.kind {
        case .bullet, .numbered, .task: indent(of: line, in: source) > base
        case .paragraph, .code, .fence: true
        default: false
        }
    }

    private static func indent(of line: Line, in source: NSString) -> Int {
        source.substring(with: line.range).prefix { $0 == " " || $0 == "\t" }.count
    }

    private static func lockedRanges(_ lines: [Line]) -> [NSRange] {
        var result: [NSRange] = []
        for (index, line) in lines.enumerated() where line.kind == .table {
            if index > 0, lines[index - 1].kind == .table, let last = result.last {
                result[result.count - 1] = NSUnionRange(last, line.range)
            } else {
                result.append(line.range)
            }
        }
        return result
    }
}
