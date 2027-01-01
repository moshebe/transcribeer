import AppKit
import HighlightedTextEditor
import MarkdownUI
import SwiftUI

/// Renders the session summary. Defaults to a rich-text render that hides
/// the raw markdown syntax (`#`, `**`, list markers, etc.); `showSource`
/// swaps in a source view — `HighlightedTextEditor` with the
/// `.markdown` preset — for copying or inspecting the underlying markup.
///
/// Each block is laid out in the direction of its own text (`SummaryBlocks`).
struct SummaryMarkdownView: View {
    let text: String
    /// Shows the Markdown text instead of the formatted summary.
    var showSource = false

    /// Active find query. When non-empty the view forces the markdown source
    /// (an `NSTextView`) so matches can be highlighted — `MarkdownUI`'s rich
    /// render has no per-substring highlight hook.
    var searchQuery: String = ""
    var activeOccurrence: Int?
    /// A double click on a block opens the editor at this UTF-16 offset.
    var onEdit: ((Int) -> Void)?

    private var searchActive: Bool { !searchQuery.isEmpty }
    // ponytail: while searching, fall back to the raw markdown source so
    // matches can be highlighted in its NSTextView. Upgrade path: render
    // markdown to an AttributedString and highlight in place (like the
    // transcript) if the raw `#`/`**` markup during search bothers people.
    private var effectiveShowSource: Bool { searchActive || showSource }

    var body: some View {
        if effectiveShowSource {
            sourceView
        } else {
            richView
        }
    }

    private var richView: some View {
        ScrollView {
            let blocks = SummaryBlocks.split(text)
            let offsets = onEdit == nil ? [] : SummaryBlocks.sourceOffsets(of: blocks, in: text)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                    blockView(block)
                        .padding(.top, block.isHeading && index > 0 ? 10 : 0)
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            if let onEdit, index < offsets.count { onEdit(offsets[index]) }
                        })
                }
            }
            .padding(.bottom, 24)
            .pageColumn()
        }
    }

    /// `MarkdownUI` does not pass the layout direction to all its nested views,
    /// so it is set on the `Markdown` view itself. The Hebrew locale keeps list
    /// numbers and alignment in line with it. The layout direction sets only
    /// the side; the marks set the word order of each paragraph.
    private func blockView(_ block: SummaryBlocks.Block) -> some View {
        Markdown(ParagraphDirectionMarks.marked(block.text, direction: block.direction))
            .markdownTextStyle(\.text) { FontSize(PageStyle.textSize) }
            .markdownBlockStyle(\.paragraph) { configuration in
                configuration.label.lineSpacing(PageStyle.lineSpacing)
            }
            // More space between list items than between the lines of one item.
            .markdownBlockStyle(\.listItem) { configuration in
                configuration.label.markdownMargin(top: .em(0.6))
            }
            // Lines between the rows only: the vertical lines of MarkdownUI are
            // in the wrong place in a right-to-left table.
            .markdownTableBorderStyle(.init(.horizontalBorders, color: .secondary.opacity(0.35)))
            .markdownBlockStyle(\.numberedListMarker) { configuration in
                Text(ParagraphDirectionMarks.listNumber(configuration.itemNumber, direction: block.direction))
                    .monospacedDigit()
                    .relativeFrame(minWidth: .em(1.5), alignment: .trailing)
            }
            .markdownBlockStyle(\.heading1) { heading($0, size: 20) }
            .markdownBlockStyle(\.heading2) { heading($0, size: 17) }
            .markdownBlockStyle(\.heading3) { heading($0, size: 15) }
            .textSelection(.enabled)
            // `.leading` is the right edge when the layout direction is RTL.
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, block.direction)
            .environment(\.locale, block.direction == .rightToLeft ? Locale(identifier: "he") : .current)
    }

    private func heading(_ configuration: BlockConfiguration, size: CGFloat) -> some View {
        configuration.label.markdownTextStyle {
            FontWeight(.semibold)
            FontSize(size)
        }
    }

    private var sourceView: some View {
        HighlightedTextEditor(text: readonlyBinding, highlightRules: .markdown)
            .introspect { editor in
                configure(editor.textView)
                SearchHighlighter.applyDeferred(
                    query: searchQuery, activeOccurrence: activeOccurrence, to: editor.textView,
                )
            }
            .pageColumn()
    }

    /// `HighlightedTextEditor` requires a two-way binding. The `get` pins
    /// to the latest `text` so streaming updates propagate; writes are
    /// ignored because `isEditable` is `false`.
    private var readonlyBinding: Binding<String> {
        Binding(get: { text }, set: { _ in })
    }

    private func configure(_ textView: NSTextView) {
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = .zero
        textView.drawsBackground = false
        // The word order follows each paragraph. The side is one for the whole
        // text, because the editor has one alignment.
        textView.baseWritingDirection = .natural
        textView.alignment = SummaryBlocks.isMostlyRightToLeft(text) ? .right : .left
        textView.isAutomaticLinkDetectionEnabled = true
        textView.isAutomaticDataDetectionEnabled = false
        textView.textContainer?.lineFragmentPadding = 0
    }
}
