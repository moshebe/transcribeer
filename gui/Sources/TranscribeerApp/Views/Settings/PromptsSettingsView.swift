import SwiftUI

/// Prompts page: the profile list on the left, the selected profile's text on
/// the right. The text saves by itself; see `PromptProfileEditor`.
struct PromptsSettingsView: View {
    @State private var editor = PromptProfileEditor()
    @Environment(SettingsRouter.self) private var router

    var body: some View {
        HStack(spacing: 0) {
            PromptProfileList(editor: editor)
                .frame(width: 190)
            Divider()
            VStack(spacing: 0) {
                PromptEditorHeader(editor: editor)
                Divider()
                PromptTextEditor(
                    text: editor.text,
                    documentID: editor.loadCount,
                    accessibilityLabel: "Text of the profile \(editor.selection)",
                    onEdit: editor.edit,
                )
                Divider()
                helpLine
            }
        }
        .onAppear {
            editor.reload(select: router.requestedProfile)
            router.requestedProfile = nil
        }
        .onChange(of: router.requestedProfile) { _, name in
            guard let name else { return }
            editor.reload(select: name)
            router.requestedProfile = nil
        }
        .onDisappear { editor.flush() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            editor.flush()
        }
        .alert("Couldn't save the prompt", isPresented: errorBinding, presenting: editor.errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var helpLine: some View {
        Text("New recordings use the profile “default”. "
            + "To use another profile, choose it when you summarize a meeting again.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { editor.errorMessage != nil },
            set: { if !$0 { editor.errorMessage = nil } },
        )
    }
}
