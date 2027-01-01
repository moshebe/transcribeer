import SwiftUI

/// Re-transcribe controls for the Transcript tab: a language picker plus a
/// split-button that re-transcribes with the configured default backend on
/// the primary action and exposes alternates (e.g. fall back to OpenAI when
/// WhisperKit struggles with a noisy recording) on the chevron. Cloud
/// backends without an API key are listed but disabled so the menu still
/// tells the user which options exist and what's blocking them.
///
/// Lives in its own file to keep `SessionDetailView` under SwiftLint's
/// `type_body_length` cap and so the language + backend overrides ship as a
/// single composable widget.
struct RetranscribeMenu: View {
    let config: AppConfig
    @Binding var language: TranscriptionLanguage
    let canTranscribe: Bool
    let hasTranscript: Bool
    let onTranscribe: (SessionDetailView.TranscribeRequest) -> Void
    /// Why "Fix Speakers…" is off, or `nil` when it can run.
    var fixSpeakersUnavailable: String? = SpeakerFixText.noTranscript
    var onFixSpeakers: () -> Void = {}
    /// Narrow page: the language is a submenu of the menu, not a picker beside it.
    var compact = false
    /// Narrow page: "Restore Previous" as a menu item, when a previous transcript exists.
    var onRestorePrevious: (() -> Void)?

    @State private var availability = TranscriptionBackendAvailability.localOnly

    var body: some View {
        HStack(spacing: 8) {
            if !compact { languagePicker }
            backendMenu
        }
        .task(id: config.transcriptionBackend) { await refreshAvailability() }
    }

    private var languagePicker: some View {
        languageChoices
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .controlSize(.small)
            .disabled(!canTranscribe)
            .help("Spoken language for the next transcript. Click \(title) to apply.")
    }

    private var languageChoices: some View {
        Picker("Transcript language", selection: $language) {
            ForEach(TranscriptionLanguage.allCases) { option in
                Text(option == .auto ? "Use Settings" : option.displayName).tag(option)
            }
        }
    }

    private var backendMenu: some View {
        let defaultBackend = TranscriptionBackend.from(config.transcriptionBackend)
        return Menu {
            ForEach(TranscriptionBackend.allCases) { backend in
                Button {
                    onTranscribe(.init(
                        language: language.whisperCode,
                        backend: backend.rawValue,
                    ))
                } label: {
                    Text(label(for: backend, default: defaultBackend))
                }
                .disabled(!isAvailable(backend))
            }
            Divider()
            Button(action: onFixSpeakers) {
                Text("Fix Speakers…")
                Text(fixSpeakersUnavailable ?? SpeakerFixText.menuSubtitle)
            }
            .disabled(fixSpeakersUnavailable != nil)
            .help(fixSpeakersUnavailable ?? SpeakerFixText.menuSubtitle)
            if compact {
                Divider()
                languageChoices
                    .pickerStyle(.menu)
                    .disabled(!canTranscribe)
                if let onRestorePrevious {
                    Button(
                        "Restore Previous Transcript",
                        systemImage: "arrow.uturn.backward",
                        action: onRestorePrevious,
                    )
                }
            }
        } label: {
            Label(title, systemImage: "waveform.badge.magnifyingglass")
        } primaryAction: {
            onTranscribe(.init(language: language.whisperCode, backend: nil))
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .disabled(!canTranscribe)
        .help("Click to \(title.lowercased()) with \(defaultBackend.displayName) — " +
              "use the chevron to pick a different backend.")
    }

    private var title: String {
        SessionDetailLogic.transcribeTitle(hasTranscript: hasTranscript)
    }

    private func label(
        for backend: TranscriptionBackend,
        default defaultBackend: TranscriptionBackend
    ) -> String {
        var text = backend.displayName
        if backend == defaultBackend {
            text += " (default)"
        } else if backend.usesAPIKey, !availability.isAvailable(backend) {
            text += " — no API key"
        }
        return text
    }

    @MainActor
    private func refreshAvailability() async {
        let resolved = await Task.detached(priority: .utility) {
            TranscriptionBackendAvailability.resolve()
        }.value
        guard !Task.isCancelled else { return }
        availability = resolved
    }

    private func isAvailable(_ backend: TranscriptionBackend) -> Bool {
        availability.isAvailable(backend)
    }
}
