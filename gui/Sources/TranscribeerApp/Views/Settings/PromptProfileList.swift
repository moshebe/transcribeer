import SwiftUI

/// The prompt profiles, with "default" first, and the button that makes a
/// new one.
struct PromptProfileList: View {
    let editor: PromptProfileEditor
    @State private var showsNewSheet = false

    var body: some View {
        VStack(spacing: 0) {
            List(selection: selection) {
                ForEach(editor.profiles, id: \.self) { name in
                    PromptProfileRow(
                        name: name,
                        isDefault: name == PromptProfileManager.defaultName,
                        isEdited: editor.hasDefaultOverride,
                    )
                    .tag(name)
                }
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Prompt profiles")

            Divider()
            Button {
                showsNewSheet = true
            } label: {
                Label("New Profile…", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .padding(10)
        }
        .sheet(isPresented: $showsNewSheet) {
            NewProfileSheet(existing: editor.profiles) { name, content in
                try editor.create(name: name, content: content)
            }
        }
    }

    private var selection: Binding<String?> {
        Binding(
            get: { editor.selection },
            set: { if let name = $0 { editor.select(name) } },
        )
    }
}

// MARK: - Row

private struct PromptProfileRow: View {
    let name: String
    let isDefault: Bool
    let isEdited: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
            if isDefault {
                Text(isEdited ? "For new recordings · edited" : "For new recordings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
