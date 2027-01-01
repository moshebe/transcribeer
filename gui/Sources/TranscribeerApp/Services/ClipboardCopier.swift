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

    /// Put `document` on `pasteboard` as HTML, RTF and plain text at once. The
    /// app that gets the paste picks the richest one it reads.
    /// Returns `false` and leaves the pasteboard untouched if it has no text.
    @discardableResult
    static func copy(_ document: ShareDocument, to pasteboard: NSPasteboard = .general) -> Bool {
        let plain = SharePlainText.render(document)
        guard !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        pasteboard.clearContents()
        var written = pasteboard.setString(plain, forType: .string)
        if let html = ShareHTML.render(document).data(using: .utf8) {
            written = pasteboard.setData(html, forType: .html) && written
        }
        if let rtf = ShareAttributedText.rtf(document) {
            written = pasteboard.setData(rtf, forType: .rtf) && written
        }
        return written
    }

    /// Put `document` on `pasteboard` as Slack text only. HTML would win over
    /// the Slack marks in Slack's composer.
    @discardableResult
    static func copyForSlack(_ document: ShareDocument, to pasteboard: NSPasteboard = .general) -> Bool {
        copy(SharePlainText.render(document, flavor: .slack), to: pasteboard)
    }

    /// Copy the on-disk `summary.md` of the session at `dir`, formatted.
    /// Returns `false` if the file is missing, unreadable or blank.
    @discardableResult
    static func copySummary(ofSessionAt dir: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        let url = dir.appendingPathComponent("summary.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return copy(ShareContent.summary(text), to: pasteboard)
    }
}
