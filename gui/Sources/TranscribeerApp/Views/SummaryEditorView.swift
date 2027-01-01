import AppKit
import SwiftUI

/// Lets the format bar reach the text view of the summary editor.
@MainActor
@Observable
final class SummaryEditorController {
    @ObservationIgnored weak var textView: SummaryTextView?
    private(set) var canUndo = false
    private(set) var canRedo = false

    func perform(_ action: SummaryEditorAction) {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.perform(action)
    }

    func undo() {
        textView?.undoManager?.undo()
        refreshUndoState()
    }

    func redo() {
        textView?.undoManager?.redo()
        refreshUndoState()
    }

    func refreshUndoState() {
        canUndo = textView?.undoManager?.canUndo ?? false
        canRedo = textView?.undoManager?.canRedo ?? false
    }
}

/// Edits the summary as Markdown source with a rich look
/// (`SummaryEditorStyler`). `text` is the file content: untouched parts stay
/// byte for byte the same.
struct SummaryEditorView: NSViewRepresentable {
    @Binding var text: String
    let controller: SummaryEditorController
    /// Where the caret starts, as a UTF-16 offset. `nil` puts it at the end.
    var initialCaret: Int?
    var searchQuery = ""
    var activeOccurrence: Int?
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, controller: controller)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        // TextKit 1: the hidden marks, the find highlight and the task box
        // use the layout manager.
        let textView = SummaryTextView.make()
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        configure(textView)
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        textView.string = text
        let caret = min(initialCaret ?? (text as NSString).length, (text as NSString).length)
        textView.setSelectedRange(NSRange(location: caret, length: 0))
        context.coordinator.restyle(textView)
        textView.onFocusOrMouseUp = { [weak coordinator = context.coordinator, weak textView] in
            guard let textView else { return }
            coordinator?.updateMarks(textView)
        }
        controller.textView = textView
        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? SummaryTextView else { return }
        context.coordinator.text = $text
        textView.onEscape = onEscape
        if textView.string != text {
            // A change from outside the editor, such as a restored version.
            textView.string = text
            context.coordinator.restyle(textView)
        }
        SearchHighlighter.applyDeferred(query: searchQuery, activeOccurrence: activeOccurrence, to: textView)
    }

    private func configure(_ textView: SummaryTextView) {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.usesFindBar = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.typingAttributes = SummaryEditorStyler.baseAttributes(direction: .natural)
        textView.setAccessibilityLabel("Summary editor")
        textView.setAccessibilityHelp("Markdown text. Command B for bold, Command I for italic, Command K for a link.")
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var text: Binding<String>
        let controller: SummaryEditorController
        private var lockedRanges: [NSRange] = []
        /// The editor's own history. Without it, Undo in the editor could
        /// undo a speaker name or a delete in the window.
        private let undoManager = UndoManager()
        private var analysis: MarkdownEditorAnalysis.Result?
        /// The text `analysis` was made from. A selection change can come
        /// before `textDidChange`; then the analysis is old and waits.
        private var analyzedText = ""

        init(text: Binding<String>, controller: SummaryEditorController) {
            self.text = text
            self.controller = controller
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func restyle(_ textView: SummaryTextView) {
            guard let storage = textView.textStorage else { return }
            let analysis = MarkdownEditorAnalysis.analyze(storage.string)
            self.analysis = analysis
            analyzedText = storage.string
            lockedRanges = analysis.lockedRanges
            textView.lockedRanges = analysis.lockedRanges
            SummaryEditorStyler.apply(analysis, to: storage)
            updateTypingAttributes(textView)
            updateMarks(textView)
        }

        /// Shows the marks in the lines with the caret or the selection and
        /// hides them in all other lines. Waits while the mouse is down.
        func updateMarks(_ textView: SummaryTextView) {
            guard !textView.isTrackingMouse, let analysis, let layoutManager = textView.summaryLayoutManager,
                  let storage = textView.textStorage
            else { return }
            guard storage.string == analyzedText else { return }
            let source = storage.string as NSString
            // Without the focus there is no caret, so every line hides its marks.
            let active = textView.hasFocus
                ? MarkdownDisplayRules.activeLines(analysis.lines, selection: textView.selectedRange())
                : []
            layoutManager.apply(MarkdownDisplayRules.rules(analysis, source: source, active: active))
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?,
        ) -> Bool {
            // `nil` is a change of attributes only.
            guard replacementString != nil else { return true }
            return !MarkdownEditorAnalysis.touchesLockedPart(affectedCharRange, locked: lockedRanges)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? SummaryTextView else { return }
            restyle(textView)
            text.wrappedValue = textView.string
            controller.refreshUndoState()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? SummaryTextView else { return }
            updateTypingAttributes(textView)
            updateMarks(textView)
        }

        /// New text takes the direction of the paragraph it goes into.
        private func updateTypingAttributes(_ textView: SummaryTextView) {
            guard let storage = textView.textStorage else { return }
            let location = min(textView.selectedRange().location, max(storage.length - 1, 0))
            var attributes = SummaryEditorStyler.baseAttributes(direction: .natural)
            if storage.length > 0,
               let style = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) {
                attributes[.paragraphStyle] = style
            }
            textView.typingAttributes = attributes
        }
    }
}
