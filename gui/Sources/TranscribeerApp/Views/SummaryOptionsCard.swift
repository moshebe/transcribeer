import SwiftUI

/// Options for the next summary: a one-time focus, the prompt profile, the
/// model and the output language. They apply to one run only, so the app-wide
/// defaults in Settings stay untouched.
struct SummaryOptionsCard: View {
    let profiles: [String]
    let modelOptions: [SummaryModelOption]
    let submitTitle: String

    @Binding var selectedProfile: String
    @Binding var selectedModel: SummaryModelOption?
    @Binding var language: TranscriptionLanguage
    @Binding var focus: String

    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Focus on").fontWeight(.semibold)
                TextField("For example: hiring, or open risks", text: $focus)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onSubmit)
                Text("Optional. Only for this summary.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            pickers
            HStack {
                OpenSettingsButton(destination: .editProfiles(selected: selectedProfile)) {
                    Text("Edit Profiles…")
                }
                .buttonStyle(.link)
                .help("Profiles are saved summary instructions. Opens Settings, Prompts.")
                Spacer()
                Button(submitTitle, action: onSubmit)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .pageCard()
    }

    private var pickers: some View {
        Form {
            Picker("Prompt profile", selection: $selectedProfile) {
                ForEach(profiles, id: \.self) { Text($0).tag($0) }
            }
            Picker("Model", selection: $selectedModel) {
                ForEach(groups, id: \.backend) { group in
                    Section(group.backend.displayName) {
                        ForEach(group.options) { Text($0.shortLabel).tag(Optional($0)) }
                    }
                }
            }
            Picker("Language", selection: $language) {
                ForEach(TranscriptionLanguage.allCases) { Text(Self.languageTitle($0)).tag($0) }
            }
        }
        .formStyle(.columns)
        .frame(maxWidth: 420, alignment: .leading)
    }

    static func languageTitle(_ language: TranscriptionLanguage) -> String {
        language == .auto ? "Same as transcript" : language.displayName
    }

    /// Options grouped by backend for the model picker's section headers.
    /// Iterates `LLMBackend.allCases` so section order is stable regardless
    /// of the incoming array's sort.
    private var groups: [(backend: LLMBackend, options: [SummaryModelOption])] {
        let grouped = Dictionary(grouping: modelOptions, by: \.backend)
        return LLMBackend.allCases.compactMap { backend in
            guard let options = grouped[backend], !options.isEmpty else { return nil }
            return (backend, options)
        }
    }
}
