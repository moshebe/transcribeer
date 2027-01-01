import Foundation
import SwiftUI

/// Reads a Markdown summary into a `ShareDocument`.
///
/// Blocks (headings, lists with check boxes, tables, quotes, code) are read
/// line by line, with the same rules as `SummaryBlocks`. Inline styles (bold,
/// italic, code, strike, links) come from Foundation's Markdown reader.
enum ShareMarkdownParser {
    static func document(_ markdown: String, header: ShareDocument.Header? = nil) -> ShareDocument {
        let clean = ShareDocument.removingMarks(markdown)
        var reader = Reader(
            lines: clean.components(separatedBy: .newlines),
            rightToLeftDocument: SummaryBlocks.isMostlyRightToLeft(clean),
        )
        return ShareDocument(header: header, blocks: reader.blocks())
    }

    /// Inline Markdown as styled runs, with the direction of the paragraph.
    static func text(_ markdown: String, rightToLeftDocument: Bool) -> ShareText {
        let runs = inlineRuns(markdown)
        let plain = runs.map(\.text).joined()
        return ShareText(
            runs: runs,
            direction: ShareDocument.direction(of: plain, rightToLeftDocument: rightToLeftDocument),
        )
    }

    private static func inlineRuns(_ markdown: String) -> [ShareRun] {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible,
        )
        guard let attributed = try? AttributedString(markdown: markdown, options: options) else {
            return [ShareRun(text: markdown)]
        }
        var runs: [ShareRun] = []
        for run in attributed.runs {
            let text = String(attributed[run.range].characters)
            var style: ShareRun.Style = []
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { style.insert(.bold) }
                if intent.contains(.emphasized) { style.insert(.italic) }
                if intent.contains(.code) { style.insert(.code) }
                if intent.contains(.strikethrough) { style.insert(.strike) }
            }
            let next = ShareRun(text: text, style: style, link: run.link)
            if let last = runs.last, last.style == next.style, last.link == next.link {
                runs[runs.count - 1].text += text
            } else {
                runs.append(next)
            }
        }
        return runs
    }
}

// MARK: - Reader

private struct Reader {
    let lines: [String]
    let rightToLeftDocument: Bool
    var index = 0

    init(lines: [String], rightToLeftDocument: Bool) {
        self.lines = lines
        self.rightToLeftDocument = rightToLeftDocument
    }

    mutating func blocks() -> [ShareBlock] {
        var result: [ShareBlock] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
            } else if let fence = Line.fence(trimmed) {
                result.append(code(fence: fence))
            } else if let heading = Line.heading(trimmed) {
                result.append(.heading(level: heading.level, text(heading.text)))
                index += 1
            } else if Line.isThematicBreak(trimmed) {
                result.append(.rule)
                index += 1
            } else if startsTable {
                result.append(.table(table()))
            } else if trimmed.hasPrefix(">") {
                result.append(.quote(quote()))
            } else if Line.listItem(lines[index]) != nil {
                result.append(contentsOf: lists().map(ShareBlock.list))
            } else {
                result.append(.paragraph(paragraph()))
            }
        }
        return result
    }

    private func text(_ markdown: String) -> ShareText {
        ShareMarkdownParser.text(markdown, rightToLeftDocument: rightToLeftDocument)
    }

    // MARK: Simple blocks

    private mutating func code(fence: String) -> ShareBlock {
        var body: [String] = []
        index += 1
        while index < lines.count {
            let line = lines[index]
            index += 1
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(fence) { break }
            body.append(line)
        }
        return .code(body.joined(separator: "\n"))
    }

    private mutating func quote() -> [ShareText] {
        var result: [ShareText] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(">") else { break }
            let body = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            if !body.isEmpty { result.append(text(body)) }
            index += 1
        }
        return result
    }

    private mutating func paragraph() -> ShareText {
        var parts: [String] = []
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }
            // A heading, fence, quote or table ends the paragraph. Only "1." or a
            // bullet starts a list: "2026. Then…" can be a wrapped line.
            if !parts.isEmpty, startsOtherBlock(line) { break }
            let hardBreak = line.hasSuffix("  ") || trimmed.hasSuffix("\\")
            var body = trimmed
            if body.hasSuffix("\\") { body.removeLast() }
            parts.append(body + (hardBreak ? "\n" : " "))
            index += 1
        }
        let joined = parts.joined()
        return text(joined.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func startsOtherBlock(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if Line.fence(trimmed) != nil || Line.heading(trimmed) != nil { return true }
        if trimmed.hasPrefix(">") || trimmed.hasPrefix("|") { return true }
        if let item = Line.listItem(line) { return !item.ordered || item.number == 1 }
        return false
    }

    // MARK: Tables

    private var startsTable: Bool {
        guard index + 1 < lines.count else { return false }
        let first = lines[index].trimmingCharacters(in: .whitespaces)
        return first.hasPrefix("|") && Line.isDelimiterRow(lines[index + 1].trimmingCharacters(in: .whitespaces))
    }

    private mutating func table() -> ShareTable {
        let header = Line.cells(lines[index]).map(text)
        index += 2
        var rows: [[ShareText]] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("|") else { break }
            var cells = Line.cells(trimmed).map(text)
            // Every row has the width of the header.
            if cells.count < header.count {
                let empty = ShareText(runs: [], direction: header.first?.direction ?? .leftToRight)
                cells += Array(repeating: empty, count: header.count - cells.count)
            }
            rows.append(Array(cells.prefix(max(header.count, 1))))
            index += 1
        }
        return ShareTable(header: header, rows: rows)
    }

    // MARK: Lists

    private struct RawItem {
        let indent: Int
        let ordered: Bool
        let number: Int
        var body: String
    }

    /// The lines of one or more lists in a row, as sibling lists.
    private mutating func lists() -> [ShareList] {
        var items: [RawItem] = []
        var afterBlank = false
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                afterBlank = true
                index += 1
                continue
            }
            if let item = Line.listItem(line) {
                items.append(RawItem(indent: item.indent, ordered: item.ordered, number: item.number, body: item.body))
            } else if !items.isEmpty, Line.indent(line) >= 2 || !afterBlank, !startsOtherBlock(line) {
                items[items.count - 1].body += " " + trimmed
            } else {
                break
            }
            afterBlank = false
            index += 1
        }
        // Give the blank lines after the list back to the block loop.
        while index > 0, index <= lines.count, lines[index - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            index -= 1
        }
        var position = 0
        var result: [ShareList] = []
        while position < items.count {
            result.append(list(items, at: &position))
        }
        return result
    }

    private func list(_ items: [RawItem], at position: inout Int) -> ShareList {
        let base = items[position].indent
        var list = ShareList(ordered: items[position].ordered, start: items[position].number, items: [])
        while position < items.count, items[position].indent >= base {
            let raw = items[position]
            if raw.indent < base + 2 {
                if raw.ordered != list.ordered, !list.items.isEmpty { break }
                list.items.append(item(raw))
                position += 1
            } else if list.items.isEmpty {
                list.items.append(item(raw))
                position += 1
            } else {
                let child = self.list(items, at: &position)
                list.items[list.items.count - 1].children.append(child)
            }
        }
        return list
    }

    private func item(_ raw: RawItem) -> ShareListItem {
        var body = raw.body
        var check = ShareListItem.Check.none
        if body.hasPrefix("[ ] ") {
            check = .open
        } else if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
            check = .done
        }
        if check != .none { body = String(body.dropFirst(4)) }
        return ShareListItem(check: check, text: text(body))
    }
}

// MARK: - Line rules

private enum Line {
    static func fence(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("```") { return "```" }
        if trimmed.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        // A closing "##" is not part of the text.
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return (hashes.count, text.trimmingCharacters(in: .whitespaces))
    }

    static func isThematicBreak(_ trimmed: String) -> Bool {
        trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil
    }

    static func isDelimiterRow(_ trimmed: String) -> Bool {
        trimmed.contains("-") && trimmed.contains("|") && trimmed.allSatisfy { "|:- \t".contains($0) }
    }

    static func indent(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    struct Item {
        let indent: Int
        let ordered: Bool
        let number: Int
        let body: String
    }

    static func listItem(_ line: String) -> Item? {
        let pattern = #"^\s*([-*+]|\d{1,9}[.)])\s+\S"#
        guard line.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let marker = trimmed.prefix { !$0.isWhitespace }
        let body = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        let number = Int(marker.prefix(while: \.isNumber))
        return Item(indent: indent(line), ordered: number != nil, number: number ?? 1, body: body)
    }

    /// The cells of a table row. `\|` is a pipe inside a cell.
    static func cells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        var cells: [String] = []
        var cell = ""
        var previous: Character?
        for character in trimmed {
            if character == "|", previous != "\\" {
                cells.append(cell)
                cell = ""
            } else if character == "|" {
                cell.removeLast()
                cell.append(character)
            } else {
                cell.append(character)
            }
            previous = character
        }
        cells.append(cell)
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
