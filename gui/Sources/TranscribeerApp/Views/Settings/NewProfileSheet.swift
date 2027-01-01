import SwiftUI

/// Sheet that makes a new prompt profile. Two ways to start: the AI writes
/// it from a short description, or a template (Blank included).
struct NewProfileSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case ai
        case template

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ai: "Create with AI"
            case .template: "Template"
            }
        }
    }

    let existing: [String]
    let probe: PromptProfileWriter.ServiceProbe
    let onCreate: (_ name: String, _ content: String) throws -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode
    @State private var draft: PromptProfileDraft
    @State private var confirmsDiscard = false

    init(
        existing: [String],
        mode: Mode = .ai,
        draft: PromptProfileDraft? = nil,
        probe: PromptProfileWriter.ServiceProbe = .live,
        onCreate: @escaping (_ name: String, _ content: String) throws -> Void,
    ) {
        self.existing = existing
        self.probe = probe
        self.onCreate = onCreate
        _mode = State(initialValue: mode)
        _draft = State(initialValue: draft ?? PromptProfileDraft(config: ConfigManager.load(), existing: existing))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("New Prompt Profile")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Start", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("How to start")
            }
            .padding([.horizontal, .top], 20)
            switch mode {
            case .ai:
                AIProfileForm(draft: draft, onCancel: requestCancel, onCreate: createFromDraft)
            case .template:
                TemplateProfileForm(existing: existing, onCancel: requestCancel, onCreate: createAndClose)
            }
        }
        .frame(width: 560)
        .frame(height: mode == .ai && (draft.hasDraft || draft.isRunning) ? 540 : nil)
        .fixedSize(horizontal: false, vertical: !(mode == .ai && (draft.hasDraft || draft.isRunning)))
        .interactiveDismissDisabled()
        .task { await draft.checkService(probe: probe) }
        .onDisappear { draft.cancel() }
        .confirmationDialog(
            "Discard the new profile?",
            isPresented: $confirmsDiscard,
        ) {
            Button("Discard", role: .destructive) { close() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("The text the AI wrote is not saved.")
        }
    }

    // MARK: - Actions

    /// Ask once before an AI draft that is not saved is thrown away.
    private func requestCancel() {
        if draft.hasUnsavedWork {
            confirmsDiscard = true
        } else {
            close()
        }
    }

    private func close() {
        draft.cancel()
        dismiss()
    }

    private func createFromDraft() throws {
        try draft.create(using: onCreate)
        close()
    }

    private func createAndClose(name: String, content: String) throws {
        try onCreate(name, content)
        close()
    }
}

// MARK: - Template

/// The profile from a template, or blank.
private struct TemplateProfileForm: View {
    let existing: [String]
    let onCancel: () -> Void
    let onCreate: (_ name: String, _ content: String) throws -> Void

    @State private var name = ""
    @State private var userEditedName = false
    @State private var selectedPresetID = Self.blankPresetID
    @State private var errorMessage: String?

    private static let blankPresetID = "blank"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: nameBinding, prompt: Text("For example: team-standup"))
                } footer: {
                    Text(nameIssue ?? "You can rename it later.")
                        .font(.callout)
                        .foregroundStyle(nameIssue == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                }
                Section {
                    Picker("Start from", selection: $selectedPresetID) {
                        Text("Blank").tag(Self.blankPresetID)
                        Divider()
                        ForEach(PromptProfileManager.presets) { preset in
                            Text(preset.title).tag(preset.id)
                        }
                    }
                    .pickerStyle(.menu)
                } footer: {
                    if let preset = selectedPreset {
                        Text(preset.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .onAppear(perform: syncNameFromPreset)
        .onChange(of: selectedPresetID) { _, _ in syncNameFromPreset() }
        .alert("Couldn't create the profile", isPresented: errorBinding, presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    /// Once the user types a name, a template change no longer replaces it.
    private var nameBinding: Binding<String> {
        Binding(
            get: { name },
            set: { name = $0; userEditedName = true },
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } },
        )
    }

    private var selectedPreset: PromptProfileManager.Preset? {
        PromptProfileManager.presets.first { $0.id == selectedPresetID }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameIssue: String? {
        PromptProfileManager.validationError(for: trimmedName, existing: existing)
    }

    private var canCreate: Bool {
        !trimmedName.isEmpty && nameIssue == nil
    }

    private func syncNameFromPreset() {
        guard !userEditedName else { return }
        name = selectedPreset?.id ?? ""
    }

    private func create() {
        guard canCreate else { return }
        do {
            try onCreate(trimmedName, selectedPreset?.content ?? "")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
