import SwiftUI

/// Name, save state and the actions for the selected prompt profile.
struct PromptEditorHeader: View {
    let editor: PromptProfileEditor

    @State private var showsRename = false
    @State private var confirmsDelete = false
    @State private var actionError: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 8)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .sheet(isPresented: $showsRename) {
            RenameProfileSheet(
                oldName: editor.selection,
                taken: editor.takenNames(excludingSelection: true),
            ) { newName in
                try editor.rename(to: newName)
            }
        }
        .confirmationDialog(dialogTitle, isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button(editor.isDefaultSelected ? "Reset" : "Delete", role: .destructive) {
                run { try editor.deleteOrReset() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(dialogMessage)
        }
        .alert("Couldn't change the profile", isPresented: errorBinding, presenting: actionError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(editor.selection)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            Text(statusText)
                .font(.callout)
                .foregroundStyle(statusIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
        .layoutPriority(1)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if editor.isDefaultSelected {
                Button("Duplicate") { run { try editor.duplicate() } }
                    .help("Make a new profile that starts with this text")
                Button("Reset to Built-in…") { confirmsDelete = true }
                    .disabled(!editor.canReset)
                    .help("Use the prompt that comes with the app again")
            } else {
                Button("Rename…") { showsRename = true }
                Button("Duplicate") { run { try editor.duplicate() } }
                    .help("Make a new profile that starts with this text")
                Button("Delete…", role: .destructive) { confirmsDelete = true }
            }
        }
        .fixedSize()
    }

    // MARK: - Text

    private var statusIsError: Bool {
        if case .failed = editor.saveState { return true }
        return false
    }

    private var statusText: String {
        let use = editor.isDefaultSelected ? "Used for new recordings" : "Used when you choose it"
        switch editor.saveState {
        case .failed: return "Not saved. Check the alert."
        case .pending: return "\(use) · Saving…"
        case .saved: return editor.showsBuiltInDefault ? "\(use) · Built-in text" : "\(use) · Saved"
        }
    }

    private var dialogTitle: String {
        editor.isDefaultSelected ? "Reset “default” to the built-in prompt?" : "Delete “\(editor.selection)”?"
    }

    private var dialogMessage: String {
        editor.isDefaultSelected
            ? "Your text for “default” goes to the Trash, and the prompt that comes with the app is used again."
            : "The profile goes to the Trash. Summaries made with it stay as they are."
    }

    // MARK: - Actions

    private func run(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } },
        )
    }
}
