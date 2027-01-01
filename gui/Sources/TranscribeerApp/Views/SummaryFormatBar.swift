import SwiftUI

/// The small format bar above the summary editor: text style, bold, italic,
/// link, lists, Undo and Redo, and the save state.
struct SummaryFormatBar: View {
    let controller: SummaryEditorController
    let status: SummaryEditState.SaveStatus

    var body: some View {
        HStack(spacing: 2) {
            styleMenu
            separator
            button("Bold", symbol: "bold", shortcut: "⌘B", action: .bold)
            button("Italic", symbol: "italic", shortcut: "⌘I", action: .italic)
            button("Link", symbol: "link", shortcut: "⌘K", action: .link)
            separator
            button("Bulleted List", symbol: "list.bullet", shortcut: "⇧⌘7", action: .block(.bullet))
            button("Numbered List", symbol: "list.number", shortcut: "⇧⌘9", action: .block(.numbered))
            button("Checklist", symbol: "checklist", shortcut: "⇧⌘L", action: .block(.task))
            separator
            iconButton("Undo", symbol: "arrow.uturn.backward", shortcut: "⌘Z", action: controller.undo)
                .disabled(!controller.canUndo)
            iconButton("Redo", symbol: "arrow.uturn.forward", shortcut: "⇧⌘Z", action: controller.redo)
                .disabled(!controller.canRedo)
            Spacer(minLength: 8)
            statusLabel
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .pageCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Format")
    }

    private var styleMenu: some View {
        Menu {
            styleItem("Body Text", shortcut: "⇧⌘B", block: .body)
            styleItem("Heading 1", shortcut: "⇧⌘T", block: .heading(1))
            styleItem("Heading 2", shortcut: "⇧⌘H", block: .heading(2))
            styleItem("Heading 3", shortcut: "⇧⌘J", block: .heading(3))
        } label: {
            Image(systemName: "textformat.size")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("Text style")
        .accessibilityLabel("Text style")
    }

    private func styleItem(_ title: String, shortcut: String, block: MarkdownEditCommands.Block) -> some View {
        Button(title) { controller.perform(.block(block)) }
            .help(shortcut)
    }

    private func button(
        _ title: String,
        symbol: String,
        shortcut: String,
        action: SummaryEditorAction,
    ) -> some View {
        iconButton(title, symbol: symbol, shortcut: shortcut) { controller.perform(action) }
    }

    private func iconButton(
        _ title: String,
        symbol: String,
        shortcut: String,
        action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .help("\(title) (\(shortcut))")
        .accessibilityLabel(title)
    }

    private var separator: some View {
        Divider().frame(height: 16).padding(.horizontal, 4)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status {
        case .unchanged:
            EmptyView()
        case .saving:
            Text("Saving…").foregroundStyle(.secondary)
        case .saved:
            Label("Saved", systemImage: "checkmark")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .help(message)
                .accessibilityLabel("Not saved: \(message)")
        }
    }
}
