import SwiftUI

// MARK: - SessionDetailView: edit the summary

extension SessionDetailView {
    /// A summary that is being written cannot be edited.
    var canEditSummary: Bool {
        !detail.summary.isEmpty && !isSummarizingThisSession
    }

    @ViewBuilder
    var summaryEditButton: some View {
        if !detail.summary.isEmpty {
            Button {
                startSummaryEdit(at: nil)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .disabled(!canEditSummary)
            .help(canEditSummary ? "Edit the summary. You can also double-click the text." : editUnavailableHelp)
        }
    }

    var summaryDoneButton: some View {
        Button("Done", action: finishSummaryEdit)
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .help("Stop editing (⌘Return or Esc). Changes are saved as you type.")
    }

    var summaryFormatBar: some View {
        SummaryFormatBar(controller: summaryEdit.controller, status: summaryEdit.status)
    }

    func summaryEditor(searchQuery: String, activeOccurrence: Int?) -> some View {
        SummaryEditorView(
            text: Binding(
                get: { summaryEdit.text },
                set: { newValue in
                    summaryEdit.text = newValue
                    summaryEdit.textDidChange(save: onSaveSummary)
                },
            ),
            controller: summaryEdit.controller,
            initialCaret: summaryEdit.initialCaret,
            searchQuery: searchQuery,
            activeOccurrence: activeOccurrence,
            onEscape: finishSummaryEdit,
        )
    }

    /// Opens the editor with the summary as it is on disk. `caret` is a
    /// UTF-16 offset; `nil` puts the caret at the end.
    func startSummaryEdit(at caret: Int?) {
        guard canEditSummary, !summaryEdit.isEditing else { return }
        closeSummaryPanels()
        summaryEdit.start(session: session.path, text: detail.summary, caret: caret)
        onSummaryEditing(session.path)
    }

    /// Saves what is left and closes the editor. When the last save fails
    /// the editor stays open with the text, and the bar shows why.
    func finishSummaryEdit() {
        guard let folder = summaryEdit.session,
              case .closed(let changed) = summaryEdit.finish(save: onSaveSummary)
        else { return }
        onSummaryEditing(nil)
        onFinishSummaryEdit(folder, changed)
    }

    private var editUnavailableHelp: String {
        "A summary that is being written cannot be edited"
    }
}
