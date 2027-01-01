import AppKit
import SwiftUI

/// Writes a `ShareDocument` as an attributed string: the source of the RTF on
/// the pasteboard and of the PDF.
///
/// Each paragraph has its own writing direction and alignment. Lists use
/// `NSTextList` with the marker in the text ("\t•\t"), as the text system
/// writes them, so the RTF keeps real lists. Tables use `NSTextTable`; in a
/// right-to-left table the first column is on the right.
enum ShareAttributedText {
    struct Look {
        var font: NSFont
        var size: CGFloat
        /// Body text color. `nil` leaves the color to the target (RTF), so a
        /// dark-mode app shows light text.
        var color: NSColor?

        /// For the pasteboard: a font that other apps and systems know.
        static let pasteboard = Self(
            font: NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12), size: 12, color: nil,
        )
        /// For a printed page.
        static let page = Self(font: .systemFont(ofSize: 11), size: 11, color: .black)
    }

    static func render(_ document: ShareDocument, look: Look = .pasteboard) -> NSAttributedString {
        let builder = Builder(look: look)
        if let header = document.header { builder.header(header) }
        for block in document.blocks { builder.block(block) }
        builder.trimLastNewline()
        return builder.result
    }

    static func rtf(_ document: ShareDocument) -> Data? {
        let text = render(document)
        return text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])
    }

    static let linkColor = NSColor(srgbRed: 0, green: 0.4, blue: 0.8, alpha: 1)
    static let secondaryColor = NSColor(srgbRed: 0.43, green: 0.43, blue: 0.45, alpha: 1)
}

// MARK: - Builder

private final class Builder {
    let look: ShareAttributedText.Look
    let result = NSMutableAttributedString()
    /// Space above the next paragraph. A table cannot carry the space under
    /// it, so the paragraph after it does.
    private var spaceBeforeNext: CGFloat = 0

    private static let borderColor = NSColor(srgbRed: 0.78, green: 0.78, blue: 0.8, alpha: 1)
    private static let headerFill = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1)

    init(look: ShareAttributedText.Look) {
        self.look = look
    }

    func trimLastNewline() {
        if result.string.hasSuffix("\n") {
            result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        }
    }

    func header(_ header: ShareDocument.Header) {
        let titleDirection = TextDirection.paragraphDirection(header.title)
        append(header.title, font: font(size: look.size * 2, bold: true), style: paragraph(titleDirection, after: 4))
        for (offset, line) in header.lines.enumerated() {
            let last = offset == header.lines.count - 1
            var attributes = attributes(font: font(size: look.size * 0.95), style: paragraph(
                TextDirection.paragraphDirection(line), after: last ? 18 : 2,
            ))
            attributes[.foregroundColor] = ShareAttributedText.secondaryColor
            result.append(NSAttributedString(string: line + "\n", attributes: attributes))
        }
    }

    func block(_ block: ShareBlock) {
        switch block {
        case let .heading(level, text):
            let scale: CGFloat = switch level {
            case 1: 1.6
            case 2: 1.35
            case 3: 1.15
            default: 1
            }
            let style = paragraph(text.direction, before: 10, after: 4)
            append(text, style: style, base: font(size: look.size * scale, bold: true))
        case let .paragraph(text):
            append(text, style: paragraph(text.direction))
        case let .list(list):
            self.list(list, parents: [])
            addSpaceAfterLastParagraph()
        case let .table(table):
            self.table(table)
        case let .quote(texts):
            for text in texts {
                let style = paragraph(text.direction, after: 4, indent: 18)
                append(text, style: style, color: ShareAttributedText.secondaryColor)
            }
        case let .code(code):
            let mono = NSFont.monospacedSystemFont(ofSize: look.size * 0.92, weight: .regular)
            append(code.replacingOccurrences(of: "\n", with: "\u{2028}"), font: mono, style: paragraph(.leftToRight))
        case .rule:
            let style = paragraph(.leftToRight)
            style.alignment = .center
            var attributes = attributes(font: font(size: look.size), style: style)
            attributes[.foregroundColor] = Self.borderColor
            result.append(NSAttributedString(string: "――――――――\n", attributes: attributes))
        }
    }

    // MARK: Lists

    private func list(_ list: ShareList, parents: [NSTextList]) {
        let format: NSTextList.MarkerFormat = list.ordered ? NSTextList.MarkerFormat("{decimal}.") : .disc
        let textList = NSTextList(markerFormat: format, options: 0)
        textList.startingItemNumber = list.start
        let lists = parents + [textList]
        let level = CGFloat(parents.count)
        for (offset, item) in list.items.enumerated() {
            let marker = switch item.check {
            case .open: "☐"
            case .done: "☑"
            case .none: textList.marker(forItemNumber: list.start + offset)
            }
            let style = paragraph(item.text.direction, after: 3)
            let markerAt = 6 + level * 20
            let textAt = 26 + level * 20
            style.tabStops = [
                NSTextTab(textAlignment: .natural, location: markerAt),
                NSTextTab(textAlignment: .natural, location: textAt),
            ]
            style.headIndent = textAt
            style.firstLineHeadIndent = 0
            // A check box is not a list marker: its list would number or dot it.
            style.textLists = item.check == .none ? lists : parents
            let line = NSMutableAttributedString(
                string: "\t\(marker)\t", attributes: attributes(font: font(size: look.size), style: style),
            )
            line.append(styled(item.text, style: style, base: font(size: look.size)))
            let end = attributes(font: font(size: look.size), style: style)
            line.append(NSAttributedString(string: "\n", attributes: end))
            result.append(line)
            for child in item.children { self.list(child, parents: lists) }
        }
    }

    private func addSpaceAfterLastParagraph() {
        guard result.length > 0 else { return }
        let index = result.length - 1
        guard let style = result.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
              let copy = style.mutableCopy() as? NSMutableParagraphStyle else { return }
        copy.paragraphSpacing = 10
        let range = (result.string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
        result.addAttribute(.paragraphStyle, value: copy, range: range)
    }

    // MARK: Tables

    private func table(_ table: ShareTable) {
        let columns = max(table.header.count, 1)
        let textTable = NSTextTable()
        textTable.numberOfColumns = columns
        textTable.collapsesBorders = true
        textTable.hidesEmptyCells = false
        let isRTL = table.direction == .rightToLeft
        for (rowIndex, row) in ([table.header] + table.rows).enumerated() {
            let cells = isRTL ? Array(row.reversed()) : row
            for (column, cell) in cells.enumerated() {
                let block = NSTextTableBlock(
                    table: textTable, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1,
                )
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(Self.borderColor)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                if rowIndex == 0 { block.backgroundColor = Self.headerFill }
                let style = paragraph(cell.direction, after: 0)
                style.textBlocks = [block]
                append(cell, style: style, base: font(size: look.size, bold: rowIndex == 0))
            }
        }
        spaceBeforeNext = 12
    }

    // MARK: Text

    private func append(_ text: ShareText, style: NSParagraphStyle, base: NSFont? = nil, color: NSColor? = nil) {
        let line = styled(text, style: style, base: base ?? font(size: look.size), color: color)
        let end = attributes(font: base ?? font(size: look.size), style: style)
        line.append(NSAttributedString(string: "\n", attributes: end))
        result.append(line)
    }

    private func append(_ string: String, font: NSFont, style: NSParagraphStyle) {
        result.append(NSAttributedString(string: string + "\n", attributes: attributes(font: font, style: style)))
    }

    private func styled(
        _ text: ShareText, style: NSParagraphStyle, base: NSFont, color: NSColor? = nil,
    ) -> NSMutableAttributedString {
        let line = NSMutableAttributedString()
        for run in text.runs {
            var string = run.text.replacingOccurrences(of: "\n", with: "\u{2028}")
            if run.style.contains(.isolated) { string = "\u{2068}\(string)\u{2069}" }
            var attributes = attributes(font: runFont(run.style, base: base), style: style)
            if let color { attributes[.foregroundColor] = color }
            if run.style.contains(.secondary) { attributes[.foregroundColor] = ShareAttributedText.secondaryColor }
            if run.style.contains(.strike) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.link] = link
                // A page has no app to color links, so it gets the color here.
                if look.color != nil { attributes[.foregroundColor] = ShareAttributedText.linkColor }
            }
            line.append(NSAttributedString(string: string, attributes: attributes))
        }
        return line
    }

    private func runFont(_ style: ShareRun.Style, base: NSFont) -> NSFont {
        if style.contains(.code) { return .monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: .regular) }
        var traits: NSFontDescriptor.SymbolicTraits = base.fontDescriptor.symbolicTraits
        if style.contains(.bold) { traits.insert(.bold) }
        if style.contains(.italic) { traits.insert(.italic) }
        let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: base.pointSize) ?? base
    }

    private func font(size: CGFloat, bold: Bool = false) -> NSFont {
        let sized = NSFont(descriptor: look.font.fontDescriptor, size: size) ?? look.font
        guard bold else { return sized }
        let descriptor = sized.fontDescriptor.withSymbolicTraits(.bold)
        return NSFont(descriptor: descriptor, size: size) ?? sized
    }

    private func attributes(font: NSFont, style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style]
        if let color = look.color { attributes[.foregroundColor] = color }
        return attributes
    }

    private func paragraph(
        _ direction: LayoutDirection, before: CGFloat = 0, after: CGFloat = 8, indent: CGFloat = 0,
    ) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        let isRTL = direction == .rightToLeft
        style.baseWritingDirection = isRTL ? .rightToLeft : .leftToRight
        style.alignment = isRTL ? .right : .left
        style.paragraphSpacingBefore = max(before, spaceBeforeNext)
        spaceBeforeNext = 0
        style.paragraphSpacing = after
        style.lineHeightMultiple = 1.15
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return style
    }
}
