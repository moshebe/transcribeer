import AppKit

/// A format command from the format bar or a shortcut.
enum SummaryEditorAction: Equatable {
    case bold
    case italic
    case link
    case block(MarkdownEditCommands.Block)

    /// The name Undo shows: "Undo Bold".
    var undoName: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .link: "Link"
        case .block(let block):
            switch block {
            case .body: "Body Text"
            case .heading(let level): "Heading \(level)"
            case .bullet: "Bulleted List"
            case .numbered: "Numbered List"
            case .task: "Checklist"
            }
        }
    }

    /// ⌘B, ⌘I, ⌘K; lists and headings as in Notes: ⇧⌘7 bullets, ⇧⌘9
    /// numbers, ⇧⌘L checklist, ⇧⌘T, ⇧⌘H and ⇧⌘J headings, ⇧⌘B body text.
    static func forShortcut(key: String, shift: Bool) -> Self? {
        switch (key, shift) {
        case ("b", false): .bold
        case ("i", false): .italic
        case ("k", false): .link
        case ("7", true): .block(.bullet)
        case ("9", true): .block(.numbered)
        case ("l", true): .block(.task)
        case ("t", true): .block(.heading(1))
        case ("h", true): .block(.heading(2))
        case ("j", true): .block(.heading(3))
        case ("b", true): .block(.body)
        default: nil
        }
    }
}

/// The text view of the summary editor. Its string is the Markdown file
/// itself. It adds list typing (Return, Tab), the format shortcuts, a click
/// on a task box, and it keeps direction marks out of typed and pasted text.
final class SummaryTextView: NSTextView {
    /// Tables, which the user cannot change here.
    var lockedRanges: [NSRange] = []
    var onEscape: (() -> Void)?
    /// True while the mouse button is down in the text. The hidden marks do
    /// not change then, so the text does not move under a drag.
    private(set) var isTrackingMouse = false
    /// The mouse button went up, or the focus came or went: the marks
    /// follow the selection again.
    var onFocusOrMouseUp: (() -> Void)?

    /// The caret is shown: the view has the focus. A view outside a window
    /// (in tests) counts as focused.
    var hasFocus: Bool {
        guard let window else { return true }
        return window.firstResponder === self
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.onFocusOrMouseUp?() } }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.onFocusOrMouseUp?() } }
        return accepted
    }

    /// A TextKit 1 text view with `SummaryLayoutManager`, which hides the
    /// Markdown marks outside the line with the caret.
    static func make() -> SummaryTextView {
        let storage = NSTextStorage()
        let layoutManager = SummaryLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        return SummaryTextView(frame: .zero, textContainer: container)
    }

    var summaryLayoutManager: SummaryLayoutManager? {
        layoutManager as? SummaryLayoutManager
    }

    // MARK: - Commands

    func perform(_ action: SummaryEditorAction) {
        let text = string
        let selection = selectedRange()
        let edit: MarkdownEditCommands.Edit? = switch action {
        case .bold: MarkdownEditCommands.toggle(.bold, in: text, selection: selection)
        case .italic: MarkdownEditCommands.toggle(.italic, in: text, selection: selection)
        case .link: MarkdownEditCommands.link(in: text, selection: selection)
        case .block(let block): MarkdownEditCommands.setBlock(block, in: text, selection: selection)
        }
        guard let edit else {
            NSSound.beep()
            return
        }
        apply(edit, undoName: action.undoName)
    }

    /// Replaces text through the normal checks, so Undo works and locked
    /// parts stay as they are.
    @discardableResult
    func apply(_ edit: MarkdownEditCommands.Edit, undoName: String?) -> Bool {
        guard let storage = textStorage, shouldChangeText(in: edit.range, replacementString: edit.replacement) else {
            NSSound.beep()
            return false
        }
        storage.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        if let undoName { undoManager?.setActionName(undoName) }
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
        return true
    }

    // MARK: - Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard window?.firstResponder === self, flags.contains(.command),
              flags.isDisjoint(with: [.option, .control]),
              let key = event.characters(byApplyingModifiers: .command)?.lowercased(),
              let action = SummaryEditorAction.forShortcut(key: key, shift: flags.contains(.shift))
        else { return super.performKeyEquivalent(with: event) }
        perform(action)
        return true
    }

    override func insertNewline(_ sender: Any?) {
        if let edit = MarkdownEditCommands.newline(in: string, selection: selectedRange()) {
            apply(edit, undoName: nil)
        } else {
            super.insertNewline(sender)
        }
    }

    override func insertTab(_ sender: Any?) {
        if let edit = MarkdownEditCommands.indent(in: string, selection: selectedRange(), outdent: false) {
            apply(edit, undoName: nil)
        } else {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        if let edit = MarkdownEditCommands.indent(in: string, selection: selectedRange(), outdent: true) {
            apply(edit, undoName: nil)
        } else {
            super.insertBacktab(sender)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape {
            onEscape()
        } else {
            super.cancelOperation(sender)
        }
    }

    // MARK: - Direction marks stay out

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(Self.cleaned(string), replacementRange: replacementRange)
    }

    /// Paste and drop: plain text only, without direction marks.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let text = pboard.string(forType: .string) else { return super.readSelection(from: pboard, type: type) }
        let clean = MarkdownEditCommands.withoutDirectionMarks(text)
        let range = rangeForUserTextChange
        guard range.location != NSNotFound, shouldChangeText(in: range, replacementString: clean) else { return false }
        textStorage?.replaceCharacters(in: range, with: clean)
        didChangeText()
        return true
    }

    private static func cleaned(_ string: Any) -> Any {
        if let text = string as? String { return MarkdownEditCommands.withoutDirectionMarks(text) }
        if let text = string as? NSAttributedString {
            return MarkdownEditCommands.withoutDirectionMarks(text.string)
        }
        return string
    }

    // MARK: - Task boxes

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        if event.clickCount == 1, let box = taskBox(near: index, point: point),
           let edit = MarkdownEditCommands.toggleTask(in: string, at: box.location) {
            apply(edit, undoName: "Checklist")
            return
        }
        // `super` runs the drag loop and returns at mouse up.
        isTrackingMouse = true
        super.mouseDown(with: event)
        isTrackingMouse = false
        onFocusOrMouseUp?()
    }

    /// The task box under the mouse. The insertion index can be on either
    /// side of the glyph that was hit, so both are checked against the box.
    private func taskBox(near index: Int, point: NSPoint) -> NSRange? {
        guard let layoutManager, let textContainer, index != NSNotFound else { return nil }
        for candidate in [index, index - 1] where candidate >= 0 && candidate < (string as NSString).length {
            guard let line = MarkdownEditCommands.line(at: candidate, in: string),
                  let box = line.taskBoxRange, NSLocationInRange(candidate, box)
            else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: box, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            rect.origin.x += textContainerOrigin.x
            rect.origin.y += textContainerOrigin.y
            if rect.insetBy(dx: -2, dy: -2).contains(point) { return box }
        }
        return nil
    }

    // MARK: - Column

    /// Keeps the text in the reading column, like the summary view.
    override func setFrameSize(_ newSize: NSSize) {
        let side = max(PageStyle.gutter, (newSize.width - PageStyle.columnWidth) / 2)
        if abs(textContainerInset.width - side) > 0.5 {
            textContainerInset = NSSize(width: side, height: 4)
        }
        super.setFrameSize(newSize)
    }
}
