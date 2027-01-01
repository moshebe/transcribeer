import SwiftUI

/// "Create with AI" in the New Profile sheet. Step 1: the user describes what
/// the summary should focus on. Step 2: the AI's text arrives live, then the
/// user reads it, edits it, asks for changes and creates the profile.
struct AIProfileForm: View {
    @Bindable var draft: PromptProfileDraft
    let onCancel: () -> Void
    let onCreate: () throws -> Void

    @Environment(SettingsRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var createError: String?
    @FocusState private var focusedField: Field?

    private enum Field {
        case description
        case change
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if draft.hasDraft {
                draftStep
            } else {
                describeStep
            }
            Spacer(minLength: 0)
            footer
        }
        .padding([.horizontal, .bottom], 20)
        .onAppear { if !draft.hasDraft, draft.description.isEmpty { focusedField = .description } }
        .alert("Couldn't create the profile", isPresented: createErrorBinding, presenting: createError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    // MARK: - Step 1

    private var describeStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("What should the summary focus on?")
                    .fontWeight(.semibold)
                TextField(
                    "What should the summary focus on?",
                    text: $draft.description,
                    prompt: Text(Self.descriptionExample),
                    axis: .vertical,
                )
                .lineLimit(4...8)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .description)
                .environment(\.layoutDirection, direction(of: draft.description))
                .disabled(draft.isRunning)
                .labelsHidden()
                Text("Hebrew or English. Say who reads the summary and what matters to you.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            serviceLine
            if case .running(.write) = draft.phase {
                livePreview
            }
            if case let .failed(.write, message) = draft.phase {
                failure(message)
            }
        }
    }

    // MARK: - Step 2

    private var draftStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Name") {
                    TextField("Name", text: nameBinding, prompt: Text("For example: customer-call"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                }
                if let issue = draft.nameIssue {
                    Text(issue)
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            if case .running = draft.phase {
                livePreview
            } else {
                PromptTextEditor(
                    text: draft.text,
                    documentID: draft.textVersion,
                    accessibilityLabel: "Text of the new profile",
                    onEdit: draft.editText,
                )
                .frame(minHeight: 160, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            }
            changeRow
            if case let .failed(.change, message) = draft.phase {
                failure(message)
            }
        }
    }

    private var changeRow: some View {
        HStack(spacing: 8) {
            TextField(
                "Change something…",
                text: $draft.changeRequest,
                prompt: Text("Change something… For example: Shorter, or Add a section for budget"),
            )
            .textFieldStyle(.roundedBorder)
            .focused($focusedField, equals: .change)
            .onSubmit(draft.requestChange)
            .disabled(draft.isRunning)
            .accessibilityLabel("Change something")
            Button("Change", action: draft.requestChange)
                .disabled(!draft.canChange)
            if draft.textBeforeChange != nil {
                Button("Undo Change", action: draft.undoChange)
                    .disabled(draft.isRunning)
            }
        }
    }

    // MARK: - Shared parts

    /// Which service runs the call, and whether it is ready.
    @ViewBuilder
    private var serviceLine: some View {
        switch draft.readiness {
        case .checking, .ready:
            Label {
                Text(PromptProfileWriter.placeLine(config: draft.config))
            } icon: {
                Image(systemName: isLocal ? "desktopcomputer" : "cloud")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        case let .notReady(reason):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(reason) Set up the summary service first, or start from a template.")
                    Button("Open Summarization Settings") {
                        router.page = .summarization
                        dismiss()
                    }
                    .buttonStyle(.link)
                }
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageCard()
        }
    }

    private var livePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(isChanging ? "Changing the profile…" : "Writing the profile…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Stop", action: draft.stop)
                    .keyboardShortcut(".", modifiers: .command)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(draft.liveText.isEmpty ? " " : draft.liveText)
                        .font(.system(size: PromptTextEditor.textSize))
                        .lineSpacing(PageStyle.lineSpacing)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .textSelection(.enabled)
                        // The text's own direction, so Hebrew reads from the right.
                        .environment(\.layoutDirection, direction(of: draft.liveText))
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: draft.liveText) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            .frame(minHeight: 120, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            .accessibilityLabel("Text the AI writes")
        }
    }

    private func failure(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Try Again", action: draft.tryAgain)
                .disabled(draft.readiness != .ready)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pageCard()
        .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            if draft.hasDraft {
                Button("Create", action: create)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.canCreate)
                    .help("Save the profile (⌘Return)")
            } else {
                Button("Write Profile", action: draft.write)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.canWrite)
                    .help("The AI writes the profile from your description (⌘Return)")
            }
        }
    }

    // MARK: - Helpers

    static let descriptionExample = "Weekly call with a customer. I care about risks, "
        + "promises we made and the next steps. Keep it short."

    private var isChanging: Bool {
        if case .running(.change) = draft.phase { return true }
        return false
    }

    private var isLocal: Bool {
        draft.config.llmBackend == LLMBackend.ollama.rawValue
            && PromptProfileWriter.isLocalHost(draft.config.ollamaHost)
    }

    /// The direction of the text itself; empty text follows the app.
    private func direction(of text: String) -> LayoutDirection {
        guard text.contains(where: \.isLetter) else { return layoutDirection }
        return TextDirection.paragraphDirection(text)
    }

    @Environment(\.layoutDirection) private var layoutDirection

    private var nameBinding: Binding<String> {
        Binding(get: { draft.name }, set: draft.editName)
    }

    private var createErrorBinding: Binding<Bool> {
        Binding(
            get: { createError != nil },
            set: { if !$0 { createError = nil } },
        )
    }

    private func create() {
        do {
            try onCreate()
        } catch {
            createError = error.localizedDescription
        }
    }
}
