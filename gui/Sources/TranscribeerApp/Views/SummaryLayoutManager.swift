import AppKit

/// The TextKit 1 layout manager of the summary editor. It applies
/// `MarkdownDisplayRules` to the glyphs only: a hidden mark gets a null
/// glyph, a list mark gets the "•" glyph, and a task box gets a wide blank
/// glyph with a check box drawn on top. The characters stay as they are, so
/// selection, copy, find, Undo and spell check work on the Markdown file.
final class SummaryLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    private(set) var actions: [Int: MarkdownDisplayRules.Action] = [:]
    private(set) var boxes: [(range: NSRange, checked: Bool)] = []

    override init() {
        super.init()
        delegate = self
        typesetter = SummaryTypesetter()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Sets new rules and lays out again only the lines whose rules changed.
    func apply(_ rules: [MarkdownDisplayRules.Rule]) {
        let new = MarkdownDisplayRules.actionsByCharacter(rules)
        guard new != actions else { return }
        let changed = Set(new.keys).union(actions.keys).filter { new[$0] != actions[$0] }
        actions = new
        boxes = rules.compactMap { rule in
            if case .box(let checked) = rule.action { return (rule.range, checked) }
            return nil
        }
        guard let storage = textStorage, let first = changed.min(), let last = changed.max() else { return }
        let length = storage.length
        let lower = min(first, length)
        let span = NSRange(location: lower, length: min(last + 1, length) - lower)
        let lines = (storage.string as NSString).lineRange(for: span)
        invalidateGlyphs(forCharacterRange: lines, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: lines, actualCharacterRange: nil)
        for container in textContainers {
            container.textView?.needsDisplay = true
        }
    }

    // MARK: - Glyphs

    // swiftlint:disable:next function_parameter_count
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: NSFont,
        forGlyphRange glyphRange: NSRange,
    ) -> Int {
        guard !actions.isEmpty else { return 0 }
        let count = glyphRange.length
        var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count))
        var newProps = Array(UnsafeBufferPointer(start: props, count: count))
        var changed = false
        for index in 0..<count {
            guard let action = actions[charIndexes[index]] else { continue }
            switch action {
            case .hide:
                // Not `.null`: TextKit puts null glyphs at the start of a
                // paragraph on the line before it, so the first line would
                // get the wrap indent. A control glyph with no width (see
                // `shouldUse`) stays on its own line.
                newProps[index] = .controlCharacter
            case .bullet:
                guard let bullet = Self.glyph(for: "\u{2022}", in: aFont) else { continue }
                newGlyphs[index] = bullet
            case .box:
                // A blank with the width of "- [ ]" (see `boundingBox`), so
                // the text starts where a wrapped line of the item starts.
                newProps[index] = .controlCharacter
            }
            changed = true
        }
        guard changed else { return 0 }
        layoutManager.setGlyphs(
            newGlyphs,
            properties: newProps,
            characterIndexes: charIndexes,
            font: aFont,
            forGlyphRange: glyphRange,
        )
        return count
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt charIndex: Int,
    ) -> NSLayoutManager.ControlCharacterAction {
        switch actions[charIndex] {
        // `.zeroAdvancement` leaves a mirrored bracket its width in a
        // right-to-left line; a blank of width zero works in both.
        case .hide, .box: .whitespace
        default: action
        }
    }

    // swiftlint:disable:next function_parameter_count
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        boundingBoxForControlGlyphAt glyphIndex: Int,
        for textContainer: NSTextContainer,
        proposedLineFragment proposedRect: NSRect,
        glyphPosition: NSPoint,
        characterIndex charIndex: Int,
    ) -> NSRect {
        var width: CGFloat = 0
        if case .box = actions[charIndex] {
            width = boxWidth(at: charIndex)
        }
        return NSRect(x: glyphPosition.x, y: 0, width: width, height: proposedRect.height)
    }

    /// The width of the hidden "- [" before the box, the box character and
    /// the "]" after it, in the font of the line.
    private func boxWidth(at charIndex: Int) -> CGFloat {
        guard let storage = textStorage, charIndex + 1 < storage.length else { return 0 }
        var start = charIndex
        while start > 0, actions[start - 1] == .hide {
            start -= 1
        }
        let range = NSRange(location: start, length: charIndex + 2 - start)
        let font = storage.attribute(.font, at: charIndex, effectiveRange: nil) as? NSFont
            ?? .systemFont(ofSize: SummaryEditorStyler.bodySize)
        return (storage.string as NSString).substring(with: range).size(withAttributes: [.font: font]).width
    }

    private static func glyph(for character: String, in font: NSFont) -> CGGlyph? {
        var chars = Array(character.utf16)
        var glyph = CGGlyph(0)
        guard CTFontGetGlyphsForCharacters(font as CTFont, &chars, &glyph, 1), glyph != 0 else { return nil }
        return glyph
    }

    // MARK: - Check boxes

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        drawShownGlyphs(in: glyphsToShow, at: origin)
        guard let container = textContainers.first else { return }
        for box in boxes where NSMaxRange(box.range) <= (textStorage?.length ?? 0) {
            let glyphs = glyphRange(forCharacterRange: box.range, actualCharacterRange: nil)
            guard NSIntersectionRange(glyphs, glyphsToShow).length > 0 else { continue }
            var rect = boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += origin.x
            rect.origin.y += origin.y
            Self.drawBox(checked: box.checked, in: rect)
        }
    }

    /// Draws the glyphs of shown characters only. In a right-to-left line a
    /// hidden bracket can still hold a real glyph, so a hidden character is
    /// left out here too.
    private func drawShownGlyphs(in glyphsToShow: NSRange, at origin: NSPoint) {
        guard !actions.isEmpty else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        var runStart = glyphsToShow.location
        for glyph in glyphsToShow.location...NSMaxRange(glyphsToShow) {
            let isEnd = glyph == NSMaxRange(glyphsToShow)
            guard isEnd || isBlank(glyph) else { continue }
            if glyph > runStart {
                super.drawGlyphs(forGlyphRange: NSRange(location: runStart, length: glyph - runStart), at: origin)
            }
            runStart = glyph + 1
        }
    }

    /// A hidden mark or a task box: nothing of its glyph is drawn.
    private func isBlank(_ glyph: Int) -> Bool {
        switch actions[characterIndexForGlyph(at: glyph)] {
        case .hide, .box: true
        default: false
        }
    }

    private static func drawBox(checked: Bool, in rect: NSRect) {
        let side = min(rect.height, 15)
        let frame = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2 - 1, width: side, height: side)
        let name = checked ? "checkmark.square.fill" : "square"
        // Palette order: the check mark, then the square.
        let colors: [NSColor] = checked ? [.white, .controlAccentColor] : [.secondaryLabelColor]
        let config = NSImage.SymbolConfiguration(pointSize: side, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: colors))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        else { return }
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: - Typesetter

/// In a right-to-left line the typesetter puts the mirrored glyph on a
/// bracket and so shows a hidden bracket again. This typesetter keeps the
/// glyph of a hidden character.
final class SummaryTypesetter: NSATSTypesetter {
    override func substituteGlyphs(in glyphRange: NSRange, withGlyphs glyphs: UnsafeMutablePointer<NSGlyph>?) {
        guard let manager = layoutManager as? SummaryLayoutManager, let glyphs, !manager.actions.isEmpty else {
            super.substituteGlyphs(in: glyphRange, withGlyphs: glyphs)
            return
        }
        // Substitute only the runs of shown glyphs: a substitution also
        // clears the control property of a hidden one.
        var runStart = 0
        for offset in 0...glyphRange.length {
            let isHidden = offset < glyphRange.length
                && manager.actions[manager.characterIndexForGlyph(at: glyphRange.location + offset)] == .hide
            guard isHidden || offset == glyphRange.length else { continue }
            if offset > runStart {
                super.substituteGlyphs(in: NSRange(location: glyphRange.location + runStart, length: offset - runStart),
                                       withGlyphs: glyphs + runStart)
            }
            runStart = offset + 1
        }
    }
}
