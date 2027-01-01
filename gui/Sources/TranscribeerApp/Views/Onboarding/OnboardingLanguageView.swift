import SwiftUI

/// Second step: the languages the user speaks in meetings. They decide which
/// speech models to download and the transcription language.
struct OnboardingLanguageView: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                languageRow(
                    code: "en",
                    title: "English",
                    detail: "Whisper model, about 1.6 GB"
                )
                Divider().padding(.leading, 44)
                languageRow(
                    code: "he",
                    title: "Hebrew · עברית",
                    detail: "ivrit.ai model, trained on Hebrew speech, about 1.5 GB"
                )
            }
            .pageCard()

            Text(footnote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footnote: String {
        switch state.selectedLanguages.count {
        case 0: "Pick at least one language."
        case 1: "Every recording is transcribed in this language. Change it later in Settings > Transcription."
        default: "Transcribeer finds the language of each recording and uses the model for it."
        }
    }

    private func languageRow(code: String, title: String, detail: String) -> some View {
        let isOn = Binding<Bool>(
            get: { state.selectedLanguages.contains(code) },
            set: { enabled in
                if enabled {
                    state.selectedLanguages.insert(code)
                } else {
                    state.selectedLanguages.remove(code)
                }
            }
        )
        return Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 6)
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
