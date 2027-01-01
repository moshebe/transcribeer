import AppKit

/// Gives the Markdown source in the summary editor its look: bigger
/// headings, bold and italic text, dim markup, a direction per paragraph and
/// a shaded table that cannot change. It sets attributes only; the
/// characters stay as they are, so no direction mark gets into the file.
@MainActor
enum SummaryEditorStyler {
    static let bodySize = PageStyle.textSize
    static let tableHelp = "Tables stay as they are. You cannot edit them here."

    static func apply(_ analysis: MarkdownEditorAnalysis.Result, to storage: NSTextStorage) {
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes(direction: analysis.isRightToLeft ? .rightToLeft : .leftToRight),
                              range: full)
        for line in analysis.lines {
            style(line, in: storage)
        }
        for span in analysis.spans where NSMaxRange(span.range) <= storage.length {
            style(span, in: storage)
        }
        storage.endEditing()
    }

    /// Attributes for new text where nothing else applies.
    static func baseAttributes(direction: NSWritingDirection) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: bodySize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle(direction: direction),
        ]
    }

    // MARK: - Lines

    private static func style(_ line: MarkdownEditorAnalysis.Line, in storage: NSTextStorage) {
        // The line break belongs to the paragraph, so the style covers it.
        let paragraph = NSRange(location: line.range.location,
                                length: min(line.range.length + 1, storage.length - line.range.location))
        let direction: NSWritingDirection = line.direction == .rightToLeft ? .rightToLeft : .leftToRight
        let style = paragraphStyle(direction: direction)
        switch line.kind {
        case .heading(let level):
            style.paragraphSpacingBefore = 10
            storage.addAttribute(.font, value: headingFont(level), range: paragraph)
        case .bullet, .numbered, .task:
            let prefix = storage.attributedSubstring(from: line.prefixRange).string
            style.headIndent = (prefix as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: bodySize)])
                .width
        case .code, .fence:
            style.lineSpacing = 0
            let mono = NSFont.monospacedSystemFont(ofSize: bodySize - 1.5, weight: .regular)
            storage.addAttribute(.font, value: mono, range: paragraph)
            storage.addAttribute(.backgroundColor, value: shade, range: paragraph)
        case .table:
            // Not monospaced: a monospaced font has no Hebrew letters.
            style.lineSpacing = 2
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: bodySize - 1), range: paragraph)
        case .blank:
            // A blank line only separates blocks: keep the gap close to the
            // space between blocks in the summary view.
            style.lineSpacing = 0
            style.maximumLineHeight = 10
        case .quote:
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: paragraph)
        case .paragraph, .rule:
            break
        }
        storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
        if line.kind == .table {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line.range)
            storage.addAttribute(.toolTip, value: tableHelp, range: line.range)
        }
        if line.kind == .fence || line.kind == .rule {
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: line.range)
        }
        styleMarker(line, in: storage)
    }

    private static func styleMarker(_ line: MarkdownEditorAnalysis.Line, in storage: NSTextStorage) {
        guard line.prefixRange.length > 0 else { return }
        storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: line.prefixRange)
        guard case .task(let checked) = line.kind, let box = line.taskBoxRange else { return }
        storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: box)
        storage.addAttribute(.cursor, value: NSCursor.pointingHand, range: box)
        if checked {
            let body = NSRange(location: NSMaxRange(line.prefixRange),
                               length: NSMaxRange(line.range) - NSMaxRange(line.prefixRange))
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: body)
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: body)
        }
    }

    // MARK: - Inline

    private static func style(_ span: MarkdownEditorAnalysis.Span, in storage: NSTextStorage) {
        let range = span.range
        switch span.style {
        case .bold, .italic, .boldItalic:
            let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
                ?? .systemFont(ofSize: bodySize)
            storage.addAttribute(.font, value: font.adding(span.style), range: range)
        case .strike:
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        case .code:
            let mono = NSFont.monospacedSystemFont(ofSize: bodySize - 1, weight: .regular)
            storage.addAttribute(.font, value: mono, range: range)
            storage.addAttribute(.backgroundColor, value: shade, range: range)
        case .linkText:
            storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range)
            storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        case .linkAddress, .linkTarget:
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
        case .syntax:
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
        }
    }

    // MARK: - Measures

    /// Resolved when drawn, so it follows light and dark mode.
    private static let shade = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.05)
    }

    private static func paragraphStyle(direction: NSWritingDirection) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = direction
        // `.natural` follows the writing direction: right for Hebrew.
        style.alignment = .natural
        style.lineSpacing = PageStyle.lineSpacing
        style.paragraphSpacing = 2
        return style
    }

    private static func headingFont(_ level: Int) -> NSFont {
        let size: CGFloat = switch level {
        case 1: 20
        case 2: 17
        case 3: 15
        default: bodySize
        }
        return .systemFont(ofSize: size, weight: .semibold)
    }
}

private extension NSFont {
    func adding(_ style: MarkdownEditorAnalysis.InlineStyle) -> NSFont {
        var traits = fontDescriptor.symbolicTraits
        switch style {
        case .bold: traits.insert(.bold)
        case .italic: traits.insert(.italic)
        case .boldItalic: traits.formUnion([.bold, .italic])
        default: break
        }
        let descriptor = fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
