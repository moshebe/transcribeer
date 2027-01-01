import AppKit
import SwiftUI
import Testing
@testable import TranscribeerApp

/// The editor's text view, in memory: its string is the file, styling adds
/// no characters, tables do not change, Undo gives back the exact bytes.
@MainActor
struct SummaryTextViewTests {
    @Test("The editor has its own Undo, apart from the window's")
    func ownUndo() {
        let host = Host("Text")
        let editor = host.coordinator.undoManager(for: host.textView)
        #expect(editor != nil)
        #expect(host.textView.undoManager === editor)
        #expect(Host("Other").textView.undoManager !== editor)
    }

    @MainActor
    final class Host {
        let scrollView: NSScrollView
        let textView: SummaryTextView
        let coordinator: SummaryEditorView.Coordinator
        var text: String

        init(_ text: String) {
            self.text = text
            let controller = SummaryEditorController()
            var box = text
            let binding = Binding(get: { box }, set: { box = $0 })
            let view = SummaryEditorView(text: binding, controller: controller)
            coordinator = view.makeCoordinator()
            textView = SummaryTextView.make()
            textView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            textView.isRichText = false
            textView.allowsUndo = true
            scrollView = NSScrollView()
            scrollView.documentView = textView
            textView.isVerticallyResizable = true
            textView.delegate = coordinator
            textView.textStorage?.delegate = coordinator
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            coordinator.restyle(textView)
            coordinator.text = Binding(
                get: { [weak self] in self?.text ?? "" },
                set: { [weak self] in self?.text = $0 },
            )
        }

        func paragraphDirection(at location: Int) -> NSWritingDirection? {
            (textView.textStorage?.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?
                .baseWritingDirection
        }
    }

    private let sample = "# סיכום\n\nThe launch stays on the 19th.\n\n**API:** הבדיקה תסתיים השבוע.\n\n"
        + "| A | B |\n|---|---|\n"

    @Test("Styling sets a direction per paragraph and adds no character")
    func stylingAddsNoCharacters() {
        let host = Host(sample)
        #expect(host.textView.string == sample)
        let english = (sample as NSString).range(of: "The launch").location
        let hebrew = (sample as NSString).range(of: "**API:**").location
        #expect(host.paragraphDirection(at: english) == .leftToRight)
        #expect(host.paragraphDirection(at: hebrew) == .rightToLeft)
    }

    @Test("Typed Hebrew goes into the file without direction marks")
    func typingHasNoMarks() {
        let host = Host(sample)
        let end = (sample as NSString).range(of: "השבוע.").location + 6
        host.textView.setSelectedRange(NSRange(location: end, length: 0))
        host.textView.insertText("\u{200F} עוד מילה", replacementRange: host.textView.selectedRange())
        #expect(host.text.contains("השבוע. עוד מילה"))
        #expect(!host.text.unicodeScalars.contains { $0.value == 0x200F || $0.value == 0x200E })
    }

    @Test("Paste takes out direction marks and keeps plain text only")
    func pasteIsClean() {
        let host = Host("Start")
        let board = NSPasteboard(name: NSPasteboard.Name("transcribeer-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("\u{200E}Acme\u{2069} ו\u{200F}דנה", forType: .string)
        host.textView.setSelectedRange(NSRange(location: 5, length: 0))
        #expect(host.textView.readSelection(from: board, type: .string))
        #expect(host.text == "StartAcme ודנה")
        board.releaseGlobally()
    }

    @Test("A table cannot change; text around it can")
    func tableIsLocked() {
        let host = Host(sample)
        let table = (sample as NSString).range(of: "| A | B |")
        host.textView.setSelectedRange(NSRange(location: table.location + 2, length: 0))
        host.textView.insertText("X", replacementRange: host.textView.selectedRange())
        #expect(host.textView.string == sample)
        host.textView.setSelectedRange(NSRange(location: 0, length: 0))
        host.textView.insertText("X", replacementRange: host.textView.selectedRange())
        #expect(host.text == "X" + sample)
    }

    @Test("Bold, then Undo, gives back the exact bytes")
    func undoRestoresBytes() throws {
        let host = Host(sample)
        let windowUndo = UndoManager()
        let window = UndoWindow(windowUndo)
        window.contentView = host.scrollView
        let undo = try #require(host.textView.undoManager)
        let word = (sample as NSString).range(of: "launch")
        host.textView.setSelectedRange(word)
        host.textView.perform(.bold)
        #expect(host.text.contains("The **launch** stays"))
        #expect(!windowUndo.canUndo, "the window's Undo is for speaker names and deletes")
        undo.undo()
        #expect(host.textView.string == sample)
        #expect(Data(host.text.utf8) == Data(sample.utf8))
    }

    @Test("Return in a list starts the next item")
    func returnInList() {
        let host = Host("- Alex")
        host.textView.setSelectedRange(NSRange(location: 6, length: 0))
        host.textView.insertNewline(nil)
        #expect(host.text == "- Alex\n- ")
    }

    @Test("Format shortcuts map to commands", arguments: [
        ("b", false, SummaryEditorAction.bold),
        ("k", false, .link),
        ("7", true, .block(.bullet)),
        ("9", true, .block(.numbered)),
        ("l", true, .block(.task)),
        ("h", true, .block(.heading(2))),
    ])
    func shortcuts(key: String, shift: Bool, action: SummaryEditorAction) {
        #expect(SummaryEditorAction.forShortcut(key: key, shift: shift) == action)
    }
}

/// A window with its own undo manager, for the Undo test.
@MainActor
private final class UndoWindow: NSWindow, NSWindowDelegate {
    private let manager: UndoManager

    init(_ manager: UndoManager) {
        self.manager = manager
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: true,
        )
        delegate = self
        isReleasedWhenClosed = false
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        manager
    }
}
