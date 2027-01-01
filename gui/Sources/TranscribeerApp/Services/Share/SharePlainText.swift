import Foundation

/// Writes a `ShareDocument` as plain text or as Slack text.
///
/// Plain text has no Markdown marks: real bullets (•), numbers, check boxes
/// (☐ ☑) and "text (address)" for a link. It has no direction marks either; the
/// target lays out each line by its own letters.
///
/// Slack text uses the marks of Slack's composer: `*bold*`, `_italic_`,
/// `~strike~`, `` `code` ``, `>` for a quote and ``` for code. Slack's help
/// lists no mark for lists, so lists use • and numbers as text. A link is
/// "text (address)": Slack links a pasted address by itself, and its
/// `<address|text>` form is for apps that post through the API, not for the
/// composer.
enum SharePlainText {
    enum Flavor { case plain, slack }

    static func render(_ document: ShareDocument, flavor: Flavor = .plain) -> String {
        var parts: [String] = []
        if let header = document.header {
            let title = flavor == .slack ? bold(header.title) : header.title
            parts.append(([title] + header.lines).joined(separator: "\n"))
        }
        parts += document.blocks.map { block($0, flavor: flavor) }.filter { !$0.isEmpty }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Blocks

    private static func block(_ block: ShareBlock, flavor: Flavor) -> String {
        switch block {
        case let .heading(_, text):
            flavor == .slack ? bold(text.plain) : text.plain
        case let .paragraph(text):
            inline(text, flavor: flavor)
        case let .list(list):
            lines(of: list, level: 0, flavor: flavor).joined(separator: "\n")
        case let .table(table):
            tableLines(table, flavor: flavor).joined(separator: "\n")
        case let .quote(texts):
            texts.map { (flavor == .slack ? ">" : "    ") + inline($0, flavor: flavor) }.joined(separator: "\n")
        case let .code(code):
            flavor == .slack ? "```\n\(code)\n```" : code
        case .rule:
            "———"
        }
    }

    private static func lines(of list: ShareList, level: Int, flavor: Flavor) -> [String] {
        let indent = String(repeating: "    ", count: level)
        var result: [String] = []
        for (offset, item) in list.items.enumerated() {
            let marker = switch item.check {
            case .open: "☐"
            case .done: "☑"
            case .none: list.ordered ? "\(list.start + offset)." : bullet(level)
            }
            result.append(indent + marker + " " + inline(item.text, flavor: flavor))
            for child in item.children {
                result += lines(of: child, level: level + 1, flavor: flavor)
            }
        }
        return result
    }

    private static func bullet(_ level: Int) -> String {
        switch level {
        case 0: "•"
        case 1: "◦"
        default: "▪"
        }
    }

    private static func tableLines(_ table: ShareTable, flavor: Flavor) -> [String] {
        let header = table.header.map { flavor == .slack ? bold($0.plain) : $0.plain }
        let rows = table.rows.map { row in row.map { inline($0, flavor: flavor) } }
        return ([header] + rows).map { $0.joined(separator: " | ") }
    }

    // MARK: Inline

    static func inline(_ text: ShareText, flavor: Flavor) -> String {
        text.runs.map { run($0, flavor: flavor) }.joined()
    }

    private static func run(_ run: ShareRun, flavor: Flavor) -> String {
        var text = run.text
        if flavor == .slack {
            if run.style.contains(.code) { text = wrap(text, "`") }
            if run.style.contains(.bold) { text = wrap(text, "*") }
            if run.style.contains(.italic) { text = wrap(text, "_") }
            if run.style.contains(.strike) { text = wrap(text, "~") }
        }
        guard let link = run.link else { return text }
        let address = link.absoluteString
        let shown = run.text.trimmingCharacters(in: .whitespaces)
        if shown.isEmpty || shown == address || address == "mailto:\(shown)" { return text.isEmpty ? address : text }
        return "\(text) (\(address))"
    }

    private static func bold(_ text: String) -> String { wrap(text, "*") }

    /// Puts `mark` around the text, not around its outer spaces: Slack reads
    /// `*bold*` only when the marks touch the words.
    private static func wrap(_ text: String, _ mark: String) -> String {
        let leading = text.prefix { $0.isWhitespace }
        let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
        let core = text.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return text }
        return leading + mark + core + mark + trailing
    }
}
