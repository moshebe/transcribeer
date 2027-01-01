import AppKit
import Foundation
import Testing
@testable import TranscribeerApp

struct ClipboardCopierTests {
    private static func privatePasteboard() -> NSPasteboard {
        NSPasteboard.withUniqueName()
    }

    @Test("Copy writes the text as is, Markdown included")
    func copiesMarkdownVerbatim() {
        let board = Self.privatePasteboard()
        defer { board.releaseGlobally() }
        let markdown = "# Title\n\n- **one**\n- שתיים\n"

        #expect(ClipboardCopier.copy(markdown, to: board))
        #expect(board.string(forType: .string) == markdown)
    }

    @Test("Copy replaces earlier content")
    func replacesPreviousContent() {
        let board = Self.privatePasteboard()
        defer { board.releaseGlobally() }
        board.setString("old", forType: .string)

        #expect(ClipboardCopier.copy("new", to: board))
        #expect(board.string(forType: .string) == "new")
    }

    @Test("Blank text does not touch the pasteboard", arguments: ["", "  ", "\n\t "])
    func blankTextIsRejected(text: String) {
        let board = Self.privatePasteboard()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)

        #expect(!ClipboardCopier.copy(text, to: board))
        #expect(board.string(forType: .string) == "keep")
    }

    @Test("copySummary reads summary.md from the session folder and copies it formatted")
    func copiesSummaryFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-copy-summary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "## Notes\n- a".write(to: dir.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        let board = Self.privatePasteboard()
        defer { board.releaseGlobally() }

        #expect(ClipboardCopier.copySummary(ofSessionAt: dir, to: board))
        #expect(board.string(forType: .string) == "Notes\n\n• a")
        #expect(board.data(forType: .html) != nil)
        #expect(board.data(forType: .rtf) != nil)
    }

    @Test("copySummary returns false when there is no summary file")
    func missingSummaryFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-copy-nosummary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = Self.privatePasteboard()
        defer { board.releaseGlobally() }

        #expect(!ClipboardCopier.copySummary(ofSessionAt: dir, to: board))
    }
}
