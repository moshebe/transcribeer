import AppKit
import SwiftUI
import TranscribeerCore
import TranscribeerSessions
import UniformTypeIdentifiers

// MARK: - SessionDetailView: copy, share and PDF

extension SessionDetailView {
    /// The lines on screen with the names the user gave to the speakers.
    private var namedTranscriptLines: [TranscriptLine] {
        detail.speakerNames.apply(to: transcriptLines)
    }

    /// "Copy" writes the summary formatted; its menu has Markdown and Slack.
    var summaryCopyButton: some View {
        CopyButton(
            title: "Copy",
            copy: { ClipboardCopier.copy(ShareContent.summary(summaryText)) },
            choices: [
                .init(title: "Copy as Markdown") { ClipboardCopier.copy(summaryText) },
                .init(title: "Copy for Slack") { ClipboardCopier.copyForSlack(ShareContent.summary(summaryText)) },
            ],
            isDisabled: !CopyButton.canCopy(text: summaryText, isBusy: isStreamingSummary),
            help: "Copy the summary with its headings, lists and links",
        )
    }

    /// "Copy" writes the transcript with speakers and times; its menu has one
    /// without times.
    var transcriptCopyButton: some View {
        CopyButton(
            title: "Copy",
            copy: { ClipboardCopier.copy(ShareContent.transcript(namedTranscriptLines)) },
            choices: [
                .init(title: "Copy without Times") {
                    ClipboardCopier.copy(ShareContent.transcript(namedTranscriptLines, style: .withoutTimes))
                },
            ],
            // Copies what is on screen. A re-run keeps the old transcript
            // there, so it stays copyable; a first run's live text is partial.
            isDisabled: !CopyButton.canCopy(text: detail.transcript, isBusy: isStreamingTranscript),
            help: "Copy the transcript with speakers and times",
        )
    }

    var summaryShareButton: some View {
        ShareButton(
            items: { [ShareAttributedText.render(summaryDocument())] },
            isDisabled: !CopyButton.canCopy(text: summaryText, isBusy: isStreamingSummary),
            help: "Share the summary",
        )
    }

    var transcriptShareButton: some View {
        ShareButton(
            items: { [ShareAttributedText.render(transcriptDocument())] },
            isDisabled: !CopyButton.canCopy(text: detail.transcript, isBusy: isStreamingTranscript),
            help: "Share the transcript",
        )
    }

    /// The summary with the title, date and people on top.
    func summaryDocument() -> ShareDocument {
        ShareContent.summary(detail.summary, header: ShareContent.header(for: detail, folder: session.path))
    }

    func transcriptDocument() -> ShareDocument {
        ShareContent.transcript(
            namedTranscriptLines,
            header: ShareContent.header(for: detail, folder: session.path),
        )
    }

    func exportSummaryPDF() {
        exportPDF(summaryDocument(), name: detail.name.isEmpty ? "Summary" : detail.name)
    }

    func exportTranscriptPDF() {
        exportPDF(transcriptDocument(), name: (detail.name.isEmpty ? "Meeting" : detail.name) + " transcript")
    }

    /// Asks where to save, then writes the PDF there. Nothing is written to a
    /// temporary file.
    private func exportPDF(_ document: ShareDocument, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = SharePDF.fileName(name)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        statusText = SharePDF.write(document, to: url)
            ? "Exported to \(url.lastPathComponent)."
            : "Export failed: the PDF could not be written."
    }
}
