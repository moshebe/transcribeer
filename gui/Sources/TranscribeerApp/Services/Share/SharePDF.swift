import AppKit

/// Lays out a `ShareDocument` on pages and writes it as a PDF.
///
/// The text system breaks the pages between lines, so a page never cuts a
/// line in half. The PDF goes straight to the file the user picks: no
/// temporary file.
@MainActor
enum SharePDF {
    static let margin: CGFloat = 54

    /// Writes the PDF to `url`. Returns `false` when the print system fails.
    @discardableResult
    static func write(
        _ document: ShareDocument, to url: URL, paperSize: NSSize = NSPrintInfo.shared.paperSize,
    ) -> Bool {
        let printInfo = NSPrintInfo()
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        printInfo.paperSize = paperSize
        printInfo.topMargin = margin
        printInfo.bottomMargin = margin
        printInfo.leftMargin = margin
        printInfo.rightMargin = margin
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false

        let width = paperSize.width - 2 * margin
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        // A printed page is white with black text, also in dark mode.
        textView.appearance = NSAppearance(named: .aqua)
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        textView.textStorage?.setAttributedString(ShareAttributedText.render(document, look: .page))
        if let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: container)
        }
        textView.sizeToFit()

        // A print operation, not `pdfOperation(with:inside:to:)`: that one
        // makes a single tall page.
        let operation = NSPrintOperation(view: textView, printInfo: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.jobTitle = document.header?.title ?? "Meeting"
        return operation.run()
    }

    /// A file name without the characters Finder does not allow.
    static func fileName(_ name: String) -> String {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (clean.isEmpty ? "Meeting" : clean) + ".pdf"
    }
}
