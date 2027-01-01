import SwiftUI

/// Summarization page: the AI service that writes summaries, its model and
/// its sign-in, and the outline of each meeting.
struct SummarizationSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void
    var runner: PipelineRunner?

    @Environment(SettingsRouter.self) private var router
    @State private var apiKey = ""
    /// The key as read from the Keychain; showing it must not write it back.
    @State private var storedKey = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var keyTask: Task<Void, Never>?
    /// Key typed in the last moment and not yet in the Keychain.
    @State private var pendingKey: (backend: String, key: String)?
    @State private var ollamaModels: [String] = []
    /// Ids from `cursor-agent --list-models`, read when that backend is selected.
    @State private var cursorModels: [String] = []

    private var backend: LLMBackend { LLMBackend.from(config.llmBackend) }

    var body: some View {
        Form {
            Section {
                Picker("Service", selection: backendBinding) {
                    ForEach(LLMBackend.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                ModelSelectionField(
                    selection: Binding(
                        get: { config.llmModel },
                        set: { config.llmModel = $0; scheduleSave() },
                    ),
                    models: SummarizationCatalog.models(for: backend, ollamaModels: ollamaModels)
                        + (backend == .cursorSubscription ? cursorModels : []),
                    onSubmit: { saveTask?.cancel(); save() },
                )
                authFields
            } header: {
                Text("AI service")
            } footer: {
                Text(authFooter)
                    .foregroundStyle(.secondary)
            }

            OutlineSettingsSection(config: $config, save: save, runner: runner)

            Section {
                LabeledContent("Prompt for new recordings") {
                    HStack(spacing: 12) {
                        Text(PromptProfileManager.defaultName)
                            .foregroundStyle(.secondary)
                        Button("Edit Prompts…") { router.page = .prompts }
                    }
                }
            } header: {
                Text("Instructions")
            } footer: {
                Text("A prompt tells the AI what to put in the summary.")
                    .foregroundStyle(.secondary)
            }
        }
        .settingsForm()
        .onAppear { loadKey(for: config.llmBackend) }
        .onDisappear(perform: flushPendingSave)
        .task(id: config.ollamaHost) {
            let models = await SummarizationCatalog.fetchOllamaModels(host: config.ollamaHost)
            guard !Task.isCancelled else { return }
            ollamaModels = models
        }
        .task { await ModelsDevService.shared.refreshIfStale() }
        .task(id: config.llmBackend) {
            guard backend == .cursorSubscription, cursorModels.isEmpty else { return }
            cursorModels = await SubscriptionCLI.cursorModels()
        }
    }

    private var backendBinding: Binding<LLMBackend> {
        Binding(
            get: { backend },
            set: { newBackend in
                flushPendingSave()
                config.llmBackend = newBackend.rawValue
                config.llmModel = SummarizationCatalog.defaultModel(
                    for: newBackend,
                    availableModels: SummarizationCatalog.models(for: newBackend, ollamaModels: ollamaModels),
                )
                loadKey(for: newBackend.rawValue)
                save()
            },
        )
    }

    @ViewBuilder
    private var authFields: some View {
        switch backend.auth {
        case .localEndpoint:
            TextField("Ollama host", text: Binding(
                get: { config.ollamaHost },
                set: { config.ollamaHost = $0; scheduleSave() },
            ))
            .onSubmit { saveTask?.cancel(); save() }
            OllamaHostStatus(host: config.ollamaHost)

        case .apiKey:
            SecureField("API key", text: $apiKey)
                .onSubmit {
                    guard !apiKey.isEmpty else { return }
                    keyTask?.cancel()
                    pendingKey = nil
                    storedKey = apiKey
                    KeychainHelper.setAPIKey(backend: backend.rawValue, key: apiKey)
                }
                .onChange(of: apiKey) { _, newValue in
                    guard !newValue.isEmpty, newValue != storedKey else { return }
                    scheduleKeychainSave(backend: backend.rawValue, key: newValue)
                }
            APIKeyStatus(backend: backend, keychainKey: apiKey)

        case .gcloudADC:
            GCloudAuthStatus()

        case .subscriptionCLI:
            if let tool = backend.subscriptionCLI {
                SubscriptionCLIStatusView(tool: tool)
            }
        }
    }

    private func loadKey(for backend: String) {
        storedKey = KeychainHelper.getAPIKey(backend: backend) ?? ""
        apiKey = storedKey
    }

    private var authFooter: String {
        switch backend.auth {
        case .localEndpoint: "Ollama runs on this Mac or on a server that you choose. Nothing goes to the cloud."
        case .apiKey: "The API key is kept in the macOS Keychain."
        case .gcloudADC: "Uses your Google Cloud sign-in from the gcloud tool."
        case .subscriptionCLI: "Uses the sign-in of the installed tool and your plan. No API key."
        }
    }

    // MARK: - Save

    /// A model name, host or key typed less than a moment ago is saved now,
    /// so a page change or a window close does not drop it.
    private func flushPendingSave() {
        if saveTask != nil {
            saveTask?.cancel()
            saveTask = nil
            save()
        }
        if let pendingKey {
            keyTask?.cancel()
            self.pendingKey = nil
            KeychainHelper.setAPIKey(backend: pendingKey.backend, key: pendingKey.key)
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                saveTask = nil
                save()
            }
        }
    }

    private func scheduleKeychainSave(backend: String, key: String) {
        keyTask?.cancel()
        pendingKey = (backend, key)
        keyTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                pendingKey = nil
                storedKey = key
                KeychainHelper.setAPIKey(backend: backend, key: key)
            }
        }
    }
}
