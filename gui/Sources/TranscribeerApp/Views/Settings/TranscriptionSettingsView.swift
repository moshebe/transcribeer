import SwiftUI
import TranscribeerCore

/// Transcription page: the engine, the language, and the settings of the
/// selected engine. Rare options are in the Advanced group at the end.
struct TranscriptionSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void
    /// Optional — when provided, the RAM warning is reactive.
    var transcriptionService: TranscriptionService?

    @State private var modelCatalog = ModelCatalogService()
    @State private var saveTask: Task<Void, Never>?
    @State private var apiKey = ""
    /// The key as read from the Keychain; showing it must not write it back.
    @State private var storedKey = ""

    private var backend: TranscriptionBackend {
        TranscriptionBackend.from(config.transcriptionBackend)
    }

    var body: some View {
        Form {
            engineSection
            switch backend {
            case .whisperkit:
                WhisperKitModelsSection(
                    config: $config,
                    save: save,
                    catalog: modelCatalog,
                    ramWarning: transcriptionService?.ramWarning,
                )
                diarizationSection
                whisperKitAdvancedSection
            case .tinyasr:
                TinyASRSettingsSection()
            case .speechAnalyzer:
                SpeechAnalyzerSettingsSection()
            case .openai, .gemini:
                cloudSection
            case .geminiSubscription:
                GeminiSubscriptionSettingsSection(
                    model: Binding(
                        get: { config.geminiSubscriptionModel },
                        set: { config.geminiSubscriptionModel = $0 },
                    ),
                    save: save,
                )
            }
        }
        .settingsForm()
        .task { await ModelsDevService.shared.refreshIfStale() }
        .onAppear(perform: loadKey)
        .onDisappear(perform: flushPendingSave)
        .task {
            // Seed the catalog with all currently-selected models so pickers
            // are never empty before the network refresh completes.
            seedCatalog()
            await modelCatalog.refresh()
            seedCatalog()
        }
    }

    private func seedCatalog() {
        for model in [config.whisperModel, config.hebrewWhisperModel, config.englishWhisperModel] {
            modelCatalog.ensureEntry(for: AppConfig.canonicalWhisperModel(model))
        }
    }

    // MARK: - Engine

    private var engineSection: some View {
        Section {
            Picker("Engine", selection: Binding(
                get: { backend },
                set: { newBackend in
                    flushPendingSave()
                    config.transcriptionBackend = newBackend.rawValue
                    save()
                    loadKey()
                },
            )) {
                ForEach(TranscriptionBackend.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            Picker("Language", selection: Binding(
                get: { TranscriptionLanguage.from(config.language) },
                set: { config.language = $0.rawValue; save() },
            )) {
                ForEach(TranscriptionLanguage.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
        } header: {
            Text("Engine and language")
        } footer: {
            Text(backendFooter + " " + languageFooterText)
                .foregroundStyle(.secondary)
        }
    }

    private var languageFooterText: String {
        if config.language == "auto" {
            return "Auto-detect finds the language first. A fixed language is faster and more reliable."
        }
        let name = TranscriptionLanguage.from(config.language).displayName
        return "Transcribes in \(name). You can change it for one meeting on its transcript."
    }

    // MARK: - WhisperKit

    private var diarizationSection: some View {
        Section {
            Picker("Speaker detection", selection: Binding(
                get: { config.diarization },
                set: { config.diarization = $0; save() },
            )) {
                Text("pyannote").tag("pyannote")
                Text("none").tag("none")
            }
        } header: {
            Text("Speakers")
        } footer: {
            Text(config.diarization == "none"
                ? "Off: the transcript has one speaker without a name."
                : "Finds the different speakers and labels them in the transcript.")
                .foregroundStyle(.secondary)
        }
    }

    private var whisperKitAdvancedSection: some View {
        AdvancedSettingsSection {
            Stepper(
                value: Binding(
                    get: { config.idleUnloadMinutes },
                    set: { config.idleUnloadMinutes = max(0, $0); save() },
                ),
                in: 0...120,
            ) {
                SettingsValueLabel(
                    title: "Free the model's memory after",
                    detail: "Time without transcription before the model unloads.",
                    value: config.idleUnloadMinutes == 0 ? "Never" : "\(config.idleUnloadMinutes) min",
                )
            }
            TextField(text: Binding(
                get: { config.whisperModelRepo },
                set: { config.whisperModelRepo = $0; scheduleSave() },
            ), prompt: Text("owner/repo")) {
                Text("Custom model repository")
                Text("A Hugging Face repository for the Other languages model. Leave empty for the list.")
            }
            .onSubmit { saveTask?.cancel(); save() }
            if !config.whisperModelRepo.isEmpty {
                TextField("Model folder in the repository", text: Binding(
                    get: { config.whisperModel },
                    set: { config.whisperModel = $0; scheduleSave() },
                ))
                .onSubmit { saveTask?.cancel(); save() }
                .help("The folder name in the repository, exactly as it is there.")
            }
            Toggle(isOn: Binding(
                get: { config.disableReducedPerformanceMode },
                set: { config.disableReducedPerformanceMode = $0; save() },
            )) {
                Text("Always use full speed")
                Text("Ignores heat, Low Power Mode and memory pressure. Not for long work on battery.")
            }
        }
    }

    // MARK: - Cloud (OpenAI / Gemini)

    private var cloudSection: some View {
        Section {
            ModelSelectionField(
                selection: cloudModelBinding,
                models: backend == .openai
                    ? ["gpt-transcribe", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1"]
                    : SummarizationCatalog.geminiTranscriptionModels,
                onSubmit: { saveTask?.cancel(); save() },
            )
            SecureField("API key", text: $apiKey)
                .onSubmit {
                    guard !apiKey.isEmpty else { return }
                    saveKey(apiKey)
                }
                .onChange(of: apiKey) { _, newValue in
                    guard !newValue.isEmpty, newValue != storedKey else { return }
                    scheduleSave()
                }
            TranscriptionAPIKeyStatus(backend: backend, keychainKey: apiKey)
        } header: {
            Text(backend.displayName)
        } footer: {
            Text(cloudFooter)
                .foregroundStyle(.secondary)
        }
    }

    private var cloudModelBinding: Binding<String> {
        Binding(
            get: {
                backend == .openai ? config.openaiTranscriptionModel : config.geminiTranscriptionModel
            },
            set: { newValue in
                if backend == .openai {
                    config.openaiTranscriptionModel = newValue
                } else {
                    config.geminiTranscriptionModel = newValue
                }
                scheduleSave()
            },
        )
    }

    // MARK: - Save

    private func loadKey() {
        storedKey = backend.usesAPIKey ? (KeychainHelper.getAPIKey(backend: backend.keychainKey) ?? "") : ""
        apiKey = storedKey
    }

    private func saveKey(_ key: String) {
        guard backend.usesAPIKey, key != storedKey else { return }
        storedKey = key
        KeychainHelper.setAPIKey(backend: backend.keychainKey, key: key)
    }

    /// One pending save for the config and the key: a page change, an engine
    /// change or a window close saves what was typed a moment ago.
    private func flushPendingSave() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        commit()
    }

    private func commit() {
        save()
        if !apiKey.isEmpty { saveKey(apiKey) }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                saveTask = nil
                commit()
            }
        }
    }
}

// MARK: - Footers

private extension TranscriptionSettingsView {
    var backendFooter: String {
        switch backend {
        case .whisperkit:
            "Runs Whisper on this Mac. No data leaves the machine."
        case .tinyasr:
            "Runs TinyASR on this Mac's CPU: small models, very fast. No data leaves the machine."
        case .speechAnalyzer:
            "Runs Apple's SpeechAnalyzer on this Mac. No data leaves the machine."
        case .openai, .gemini:
            "Sends the audio to \(backend.displayName). Needs an API key."
        case .geminiSubscription:
            "Sends the audio to Gemini with the Antigravity tool and your Google account. No API key."
        }
    }

    var cloudFooter: String {
        switch backend {
        case .whisperkit, .tinyasr, .speechAnalyzer, .geminiSubscription:
            ""
        case .openai:
            "The key is kept in the macOS Keychain. Long files are sent in 10-minute parts. "
                + "whisper-1 gives a time for each sentence; gpt-transcribe gives one for each part."
        case .gemini:
            "Use a Google AI Studio key; it is kept in the macOS Keychain. "
                + "Long files are sent in 10-minute parts. You can type a model name that is not in the list."
        }
    }
}
