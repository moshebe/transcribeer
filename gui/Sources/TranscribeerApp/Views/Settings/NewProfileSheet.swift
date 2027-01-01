import SwiftUI

/// Sheet that makes a new prompt profile, blank or from a template, so the
/// user does not start from an empty page.
struct NewProfileSheet: View {
    let existing: [String]
    let onCreate: (_ name: String, _ content: String) throws -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var userEditedName = false
    @State private var selectedPresetID = Self.blankPresetID
    @State private var errorMessage: String?

    private static let blankPresetID = "blank"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New Prompt Profile")
                .font(.headline)
                .padding([.horizontal, .top], 20)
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
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: syncNameFromPreset)
        .onChange(of: selectedPresetID) { _, _ in syncNameFromPreset() }
        .alert("Couldn't create the profile", isPresented: errorBinding, presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    // MARK: - Bindings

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

    // MARK: - Derived state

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

    // MARK: - Actions

    private func syncNameFromPreset() {
        guard !userEditedName else { return }
        name = selectedPreset?.id ?? ""
    }

    private func create() {
        guard canCreate else { return }
        do {
            try onCreate(trimmedName, selectedPreset?.content ?? "")
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
