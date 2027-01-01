import AppKit
import SwiftUI

/// Plain-text editor for a prompt: proportional text with room between
/// lines, a reading width in wide windows, and a direction for each
/// paragraph, so Hebrew reads from the right and English from the left.
///
/// `documentID` changes when the text comes from disk (another profile, a
/// reset). The editor then replaces its text and starts a new undo history.
struct PromptTextEditor: NSViewRepresentable {
    let text: String
    let documentID: Int
    let accessibilityLabel: String
    let onEdit: (String) -> Void

    static let textSize: CGFloat = 14
    static let lineSpacing: CGFloat = 5
    static let maxLineWidth: CGFloat = 680

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ReadingWidthTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.font = Self.font
        textView.defaultParagraphStyle = Self.paragraphStyle
        textView.typingAttributes = Self.attributes
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(accessibilityLabel)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.borderType = .noBorder

        context.coordinator.load(text, into: textView, documentID: documentID)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.setAccessibilityLabel(accessibilityLabel)
        if context.coordinator.documentID != documentID {
            context.coordinator.load(text, into: textView, documentID: documentID)
        }
    }

    // MARK: - Text style

    static var font: NSFont { .systemFont(ofSize: textSize) }

    static var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = 2
        // Natural: each paragraph takes its direction from its first letter.
        style.baseWritingDirection = .natural
        style.alignment = .natural
        return style
    }

    static var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .paragraphStyle: paragraphStyle, .foregroundColor: NSColor.textColor]
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextEditor
        private(set) var documentID: Int?
        /// One history per document, so Undo stays inside the profile shown.
        private let undoManager = UndoManager()

        init(parent: PromptTextEditor) {
            self.parent = parent
        }

        func load(_ text: String, into textView: NSTextView, documentID: Int) {
            self.documentID = documentID
            let styled = NSAttributedString(string: text, attributes: PromptTextEditor.attributes)
            textView.textStorage?.setAttributedString(styled)
            textView.typingAttributes = PromptTextEditor.attributes
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scrollToBeginningOfDocument(nil)
            undoManager.removeAllActions()
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.onEdit(textView.string)
        }
    }
}

/// Keeps lines at a comfortable length: in a wide window the side margins
/// grow, so the text stays in a centered column.
private final class ReadingWidthTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let side = max(24, (newSize.width - PromptTextEditor.maxLineWidth) / 2)
        let inset = NSSize(width: side, height: 20)
        if textContainerInset != inset { textContainerInset = inset }
    }
}
