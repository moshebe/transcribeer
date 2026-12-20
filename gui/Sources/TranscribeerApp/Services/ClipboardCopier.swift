import AppKit

/// Writes session text to a pasteboard. The pasteboard is a parameter so
/// tests can use a private one and never touch the user's clipboard.
enum ClipboardCopier {
    /// Put `text` on `pasteboard` as plain string.
    /// Returns `false` and leaves the pasteboard untouched if `text` is blank.
    @discardableResult
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Copy the on-disk `summary.md` of the session at `dir`.
    /// Returns `false` if the file is missing, unreadable or blank.
    @discardableResult
    static func copySummary(ofSessionAt dir: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        let url = dir.appendingPathComponent("summary.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return copy(text, to: pasteboard)
    }
}
