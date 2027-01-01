import Foundation
import SwiftUI

/// Splits a Markdown summary into blocks, so each one is laid out in the
/// direction of its own text. A summary often mixes Hebrew paragraphs, English
/// headings and lists with both.
enum SummaryBlocks {
    struct Block: Equatable {
        let text: String
        let direction: LayoutDirection

        var isHeading: Bool { text.hasPrefix("#") }
    }

    /// From this share of right-to-left letters on, the summary counts as a
    /// right-to-left text that also has Latin names and terms.
    private static let mostlyRTLShare = 0.3

    static func isMostlyRightToLeft(_ markdown: String) -> Bool {
        TextDirection.rightToLeftShare(withoutAddresses(markdown)) >= mostlyRTLShare
    }

    /// The address of a link is not text that the reader sees, so its letters
    /// do not count for the direction.
    private static func withoutAddresses(_ markdown: String) -> String {
        markdown.replacingOccurrences(
            of: #"(?<=\])\([^)]*\)|<?https?://\S+"#, with: "", options: .regularExpression,
        )
    }

    /// The direction of one block. The summary editor uses it too, so a
    /// paragraph has the same direction while the user edits it.
    static func direction(of text: String, isRTLDocument: Bool) -> LayoutDirection {
        // In a Hebrew summary, a Hebrew sentence with many English terms
        // can have more Latin letters, but it still reads from the right.
        if isRTLDocument, TextDirection.startsRightToLeft(text) { return .rightToLeft }
        return TextDirection.paragraphDirection(withoutAddresses(text))
    }

    static func split(_ markdown: String) -> [Block] {
        let isRTLDocument = isMostlyRightToLeft(markdown)
        func direction(_ text: String) -> LayoutDirection {
            Self.direction(of: text, isRTLDocument: isRTLDocument)
        }
        return chunks(markdown).flatMap { lines -> [Block] in
            guard let first = lines.first, isListItem(first) else {
                let text = lines.joined(separator: "\n")
                return [Block(text: text, direction: direction(text))]
            }
            return merged(listItems(lines).map { Block(text: $0, direction: direction($0)) })
        }
    }

    // MARK: - Chunks

    /// Paragraphs, headings, whole lists, tables and code fences.
    private static func chunks(_ markdown: String) -> [[String]] {
        var result: [[String]] = []
        var current: [String] = []
        var fence: String?
        func flush() {
            while let last = current.last, isBlank(last) { current.removeLast() }
            if !current.isEmpty { result.append(current) }
            current = []
        }
        for line in markdown.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                current.append(line)
                if trimmed.hasPrefix(open) { fence = nil }
                continue
            }
            let inList = current.first.map(isListItem) ?? false
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                // An indented fence belongs to the list item above it.
                if !(inList && isIndented(line)) { flush() }
                fence = String(trimmed.prefix(3))
                current.append(line)
            } else if trimmed.isEmpty {
                // A list can have blank lines between its items.
                if inList { current.append(line) } else { flush() }
            } else if trimmed.hasPrefix("#") {
                flush()
                result.append([line])
            } else if inList {
                let afterBlank = current.last.map(isBlank) ?? false
                if afterBlank, !isListItem(line), !isIndented(line) { flush() }
                current.append(line)
            } else {
                // Only "1." can end a paragraph: "2026. Then…" can be a wrapped line.
                if isListItem(line), current.isEmpty || (number(of: line) ?? 1) == 1 { flush() }
                current.append(line)
            }
        }
        flush()
        return result
    }

    // MARK: - Lists

    /// Top-level items, each with its nested lines.
    private static func listItems(_ lines: [String]) -> [String] {
        let base = lines.first.map(indent) ?? 0
        var items: [[String]] = []
        for line in lines {
            if items.isEmpty || (isListItem(line) && indent(line) <= base) {
                items.append([line])
            } else {
                items[items.count - 1].append(line)
            }
        }
        let texts = items.map { $0.joined(separator: "\n") }
        guard let start = texts.first.flatMap(number(of:)) else { return texts }
        // Markdown counts from the first number. Write the real numbers, so a
        // list that is split by direction goes on counting.
        return texts.enumerated().map { index, text in
            text.replacingOccurrences(
                of: #"^(\s*)\d+"#, with: "$1\(start + index)", options: .regularExpression,
            )
        }
    }

    /// The number of an ordered list item, or `nil`.
    private static func number(of line: String) -> Int? {
        guard isListItem(line) else { return nil }
        return Int(line.trimmingCharacters(in: .whitespaces).prefix(while: \.isNumber))
    }

    /// Joins neighbors with one direction, so they stay one list.
    private static func merged(_ items: [Block]) -> [Block] {
        items.reduce(into: []) { result, item in
            if let last = result.last, last.direction == item.direction {
                result[result.count - 1] = Block(text: last.text + "\n" + item.text, direction: last.direction)
            } else {
                result.append(item)
            }
        }
    }

    // MARK: - Lines

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    private static func indent(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    private static func isIndented(_ line: String) -> Bool {
        indent(line) >= 2
    }

    private static func isListItem(_ line: String) -> Bool {
        line.range(of: #"^\s*([-*+]|\d{1,9}[.)])\s+\S"#, options: .regularExpression) != nil
    }
}
