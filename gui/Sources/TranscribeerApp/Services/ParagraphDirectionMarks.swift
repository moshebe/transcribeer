import Foundation
import SwiftUI

/// Adds a direction mark at the start of a Markdown paragraph whose first
/// letter has the other direction than its block.
///
/// SwiftUI `Text` takes the word order of a paragraph from its first strong
/// letter; `layoutDirection` only sets the side. So in a Hebrew block an item
/// that starts with "**API:**" reads left to right, with its full stop at the
/// start. A right-to-left mark (U+200F) before the first letter fixes the
/// order; a left-to-right mark (U+200E) does the same in an English block.
///
/// For display only: the file, the source view, Copy, search and exports use
/// the text without marks.
enum ParagraphDirectionMarks {
    static let rightToLeftMark = "\u{200F}"
    static let leftToRightMark = "\u{200E}"

    static func mark(for direction: LayoutDirection) -> String {
        direction == .rightToLeft ? rightToLeftMark : leftToRightMark
    }

    /// `markdown` with a mark at the start of each paragraph, heading, list
    /// item, quote line and table cell that needs one.
    static func marked(_ markdown: String, direction: LayoutDirection) -> String {
        var result: [String] = []
        var fence: String?
        // The line before ends inside a paragraph, so this line goes on with it.
        var inParagraph = false
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                result.append(line)
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                inParagraph = false
                result.append(line)
            } else if trimmed.isEmpty || isThematicBreak(trimmed) {
                inParagraph = false
                result.append(line)
            } else if trimmed.hasPrefix("|") {
                inParagraph = false
                result.append(isDelimiterRow(trimmed) ? line : markedRow(line, direction: direction))
            } else {
                let prefix = blockPrefix(of: line)
                let startsParagraph = !inParagraph || prefix.contains { !$0.isWhitespace }
                result.append(startsParagraph ? markedText(line, after: prefix, direction: direction) : line)
                // A heading is one line. A hard break ("  " or "\" at the end)
                // starts a new paragraph for the word order, too.
                inParagraph = !prefix.contains("#") && !line.hasSuffix("  ") && !line.hasSuffix("\\")
            }
        }
        return result.joined(separator: "\n")
    }

    /// The text of a numbered list marker. The mark keeps the full stop on
    /// the side of the text: "1." reads ".1" from the right.
    static func listNumber(_ number: Int, direction: LayoutDirection) -> String {
        direction == .rightToLeft ? "\(rightToLeftMark)\(number)." : "\(number)."
    }

    /// "Speaker: " for a transcript line. The isolates keep a speaker name in
    /// the other script from changing the order of the words next to it; a name
    /// in the same script needs none, and copied text stays clean. `Text` takes
    /// the word order from the first letter outside the isolate, so a Hebrew
    /// line that starts with an English word also gets a mark.
    static func speakerPrefix(_ speaker: String, text: String, direction: LayoutDirection) -> String {
        let isRTL = direction == .rightToLeft
        let isOtherScript = TextDirection.startsRightToLeft(speaker) != isRTL
        let firstLetters = isOtherScript ? text : speaker
        let needsMark = firstLetters.contains(where: \.isLetter)
            && TextDirection.startsRightToLeft(firstLetters) != isRTL
        let name = isOtherScript ? "\u{2068}\(speaker)\u{2069}" : speaker
        return (needsMark ? mark(for: direction) : "") + name + ": "
    }

    // MARK: - Lines

    /// Indent, quote marks, list marker, task box and heading marks.
    private static let prefixPattern =
        #"^(?:\s*(?:>|[-*+](?=\s)|\d{1,9}[.)](?=\s)|\[[ xX]\](?=\s)|#{1,6}(?=\s|$)))*\s*"#

    private static func blockPrefix(of line: String) -> Substring {
        guard let range = line.range(of: prefixPattern, options: .regularExpression) else { return "" }
        return line[range]
    }

    /// Inserts the mark after `prefix` and after a leading `**`, `_` or `~~`:
    /// a mark before them can stop them from being read as emphasis.
    private static func markedText(_ line: String, after prefix: Substring, direction: LayoutDirection) -> String {
        let rest = line[prefix.endIndex...]
        guard needsMark(rest, direction: direction) else { return line }
        let delimiters = rest.prefix { "*_~".contains($0) }
        return String(line[..<delimiters.endIndex]) + mark(for: direction) + String(line[delimiters.endIndex...])
    }

    private static func needsMark(_ text: Substring, direction: LayoutDirection) -> Bool {
        guard text.contains(where: \.isLetter) else { return false }
        return TextDirection.startsRightToLeft(String(text)) != (direction == .rightToLeft)
    }

    /// Each cell is its own paragraph. `\|` is a pipe inside a cell.
    private static func markedRow(_ line: String, direction: LayoutDirection) -> String {
        var cells: [String] = []
        var cell = ""
        var previous: Character?
        for character in line {
            if character == "|", previous != "\\" {
                cells.append(cell)
                cell = ""
            } else {
                cell.append(character)
            }
            previous = character
        }
        cells.append(cell)
        return cells.map { cell in
            let leading = cell.prefix(while: \.isWhitespace)
            return markedText(cell, after: leading, direction: direction)
        }.joined(separator: "|")
    }

    private static func isDelimiterRow(_ trimmed: String) -> Bool {
        trimmed.allSatisfy { "|:- \t".contains($0) }
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        trimmed.range(of: #"^([-*_=])(\s*\1){2,}$"#, options: .regularExpression) != nil
    }
}
