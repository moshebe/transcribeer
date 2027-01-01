import Foundation
import SwiftUI

/// Writes a `ShareDocument` as HTML for the pasteboard.
///
/// Mail, document and chat apps read pasted HTML. Each paragraph, heading,
/// list item and table gets `dir` and the matching `text-align`, so a Hebrew
/// paragraph stays right to left next to an English one. Check boxes are the
/// characters ☐ and ☑: most targets drop `<input>` elements.
enum ShareHTML {
    static func render(_ document: ShareDocument) -> String {
        var body = ""
        if let header = document.header {
            body += element("h1", direction: TextDirection.paragraphDirection(header.title), escape(header.title))
            for line in header.lines {
                let direction = TextDirection.paragraphDirection(line)
                body += element("p", direction: direction, escape(line), style: "color:#6e6e73")
            }
        }
        body += document.blocks.map(block).joined()
        return "<html><head><meta charset=\"utf-8\"></head><body>" + body + "</body></html>"
    }

    // MARK: Blocks

    private static func block(_ block: ShareBlock) -> String {
        switch block {
        case let .heading(level, text):
            element("h\(min(max(level, 1), 6))", direction: text.direction, inline(text))
        case let .paragraph(text):
            element("p", direction: text.direction, inline(text).replacingOccurrences(of: "\n", with: "<br>"))
        case let .list(list):
            listHTML(list)
        case let .table(table):
            tableHTML(table)
        case let .quote(texts):
            "<blockquote>" + texts.map { element("p", direction: $0.direction, inline($0)) }.joined() + "</blockquote>"
        case let .code(code):
            "<pre dir=\"ltr\"><code>" + escape(code) + "</code></pre>"
        case .rule:
            "<hr>"
        }
    }

    private static func listHTML(_ list: ShareList) -> String {
        let tag = list.ordered ? "ol" : "ul"
        let start = list.ordered && list.start != 1 ? " start=\"\(list.start)\"" : ""
        let items = list.items.map { item in
            var content = inline(item.text)
            var style = ""
            switch item.check {
            case .open: content = "☐ " + content
            case .done: content = "☑ " + content
            case .none: break
            }
            if item.check != .none { style = "list-style-type:none" }
            content += item.children.map(listHTML).joined()
            return element("li", direction: item.text.direction, content, style: style)
        }.joined()
        return "<\(tag)\(attributes(list.direction))\(start)>" + items + "</\(tag)>"
    }

    private static func tableHTML(_ table: ShareTable) -> String {
        let cell = "border:1px solid #c7c7cc;padding:4px 8px;vertical-align:top"
        let header = table.header.map { text in
            element("th", direction: text.direction, inline(text), style: cell + ";background:#f2f2f7")
        }.joined()
        let rows = table.rows.map { row in
            "<tr>" + row.map { element("td", direction: $0.direction, inline($0), style: cell) }.joined() + "</tr>"
        }.joined()
        return "<table\(attributes(table.direction, style: "border-collapse:collapse"))>"
            + "<thead><tr>" + header + "</tr></thead><tbody>" + rows + "</tbody></table>"
    }

    // MARK: Inline

    static func inline(_ text: ShareText) -> String {
        text.runs.map(run).joined()
    }

    private static func run(_ run: ShareRun) -> String {
        var html = escape(run.text)
        if run.style.contains(.code) { html = "<code>\(html)</code>" }
        if run.style.contains(.bold) { html = "<b>\(html)</b>" }
        if run.style.contains(.italic) { html = "<i>\(html)</i>" }
        if run.style.contains(.strike) { html = "<s>\(html)</s>" }
        if run.style.contains(.secondary) { html = "<span style=\"color:#6e6e73\">\(html)</span>" }
        // An isolate keeps a name in the other script from moving the words next to it.
        if run.style.contains(.isolated) { html = "<bdi>\(html)</bdi>" }
        if let link = run.link, let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            html = "<a href=\"\(escape(link.absoluteString))\">\(html)</a>"
        }
        return html
    }

    // MARK: Helpers

    private static func element(
        _ tag: String, direction: LayoutDirection, _ content: String, style: String = "",
    ) -> String {
        "<\(tag)\(attributes(direction, style: style))>\(content)</\(tag)>"
    }

    private static func attributes(_ direction: LayoutDirection, style: String = "") -> String {
        let isRTL = direction == .rightToLeft
        let align = "direction:\(isRTL ? "rtl" : "ltr");text-align:\(isRTL ? "right" : "left")"
        let all = style.isEmpty ? align : align + ";" + style
        return " dir=\"\(isRTL ? "rtl" : "ltr")\" style=\"\(all)\""
    }

    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }
}
