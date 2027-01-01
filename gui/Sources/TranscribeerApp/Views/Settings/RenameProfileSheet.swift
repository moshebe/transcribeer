import SwiftUI

/// Sheet that gives a prompt profile a new name.
struct RenameProfileSheet: View {
    let oldName: String
    let taken: [String]
    let onRename: (_ newName: String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename “\(oldName)”")
                .font(.headline)
            TextField("New name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(rename)
            Text(nameIssue ?? "Summaries made with this profile keep their text.")
                .font(.callout)
                .foregroundStyle(nameIssue == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: rename)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRename)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { name = oldName }
        .alert("Couldn't rename the profile", isPresented: errorBinding, presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameIssue: String? {
        PromptProfileManager.validationError(for: trimmedName, existing: taken)
    }

    private var canRename: Bool {
        !trimmedName.isEmpty && trimmedName != oldName && nameIssue == nil
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } },
        )
    }

    private func rename() {
        guard canRename else { return }
        do {
            try onRename(trimmedName)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
