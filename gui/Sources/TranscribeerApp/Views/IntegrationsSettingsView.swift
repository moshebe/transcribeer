import AppKit
import SwiftUI

/// Settings tab for post-pipeline integrations: Obsidian, clipboard, file export.
struct IntegrationsSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void

    var body: some View {
        Form {
            // MARK: Meeting notes folder
            Section {
                Toggle(isOn: Binding(
                    get: { config.integrations.exportFolderEnabled },
                    set: { config.integrations.exportFolderEnabled = $0; save() }
                )) {
                    Text("Save meeting notes to a folder")
                    Text("The summary and the transcript as Markdown files, after each run.")
                }

                HStack {
                    TextField("Folder", text: Binding(
                        get: { config.integrations.exportFolderPath },
                        set: { config.integrations.exportFolderPath = $0; save() }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .disabled(!config.integrations.exportFolderEnabled)

                    Button("Choose…") {
                        chooseExportFolder()
                    }
                    .disabled(!config.integrations.exportFolderEnabled)

                    cloudFolderMenu
                        .disabled(!config.integrations.exportFolderEnabled)
                }

                Toggle("Include the audio recording", isOn: Binding(
                    get: { config.integrations.exportIncludeAudio },
                    set: { config.integrations.exportIncludeAudio = $0; save() }
                ))
                .disabled(!config.integrations.exportFolderEnabled)
            } header: {
                Text("Notes folder and backup")
            } footer: {
                Text("A new run replaces the older files of the same meeting. Choose an iCloud Drive or "
                    + "Google Drive folder to keep a backup. Check your company's rules before you copy audio.")
                    .foregroundStyle(.secondary)
            }

            // MARK: Obsidian
            Section {
                Toggle("Import meetings into Obsidian", isOn: Binding(
                    get: { config.integrations.obsidianEnabled },
                    set: { config.integrations.obsidianEnabled = $0; save() }
                ))

                HStack {
                    TextField("Vault path", text: Binding(
                        get: { config.integrations.obsidianVaultPath },
                        set: { config.integrations.obsidianVaultPath = $0; save() }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .disabled(!config.integrations.obsidianEnabled)

                    Button("Choose vault…") {
                        chooseVaultPath()
                    }
                    .disabled(!config.integrations.obsidianEnabled)
                }
            } header: {
                Text("Obsidian")
            } footer: {
                Text("The Transcribeer plugin for Obsidian imports each meeting into this vault.")
                    .foregroundStyle(.secondary)
            }

            // MARK: Clipboard
            Section {
                Toggle("Copy summary to clipboard after recording", isOn: Binding(
                    get: { config.integrations.clipboardCopySummary },
                    set: { config.integrations.clipboardCopySummary = $0; save() }
                ))

                Toggle("Copy transcript to clipboard after recording", isOn: Binding(
                    get: { config.integrations.clipboardCopyTranscript },
                    set: { config.integrations.clipboardCopyTranscript = $0; save() }
                ))
            } header: {
                Text("Clipboard")
            } footer: {
                Text("When both are on, the transcript replaces the summary on the clipboard.")
                    .foregroundStyle(.secondary)
            }

            // MARK: File export
            Section {
                Toggle("Save SRT subtitle file", isOn: Binding(
                    get: { config.integrations.exportFormats.contains("srt") },
                    set: { enabled in
                        toggleFormat("srt", enabled: enabled)
                        save()
                    }
                ))

                Toggle("Save VTT subtitle file", isOn: Binding(
                    get: { config.integrations.exportFormats.contains("vtt") },
                    set: { enabled in
                        toggleFormat("vtt", enabled: enabled)
                        save()
                    }
                ))
            } header: {
                Text("Subtitles")
            } footer: {
                Text("Saved next to the transcript when a recording is done.")
                    .foregroundStyle(.secondary)
            }

            // MARK: AI assistants
            AgentIndexSettingsSection(config: $config, save: save)
            MCPSettingsSection()
        }
        .settingsForm()
    }

    // MARK: - Helpers

    private func toggleFormat(_ format: String, enabled: Bool) {
        if enabled {
            if !config.integrations.exportFormats.contains(format) {
                config.integrations.exportFormats.append(format)
            }
        } else {
            config.integrations.exportFormats.removeAll { $0 == format }
        }
    }

    private func chooseVaultPath() {
        guard let url = chooseFolder(message: "Select your Obsidian vault folder") else { return }
        config.integrations.obsidianVaultPath = url.path
        save()
    }

    private func chooseExportFolder() {
        guard let url = chooseFolder(message: "Select the folder for meeting notes") else { return }
        config.integrations.exportFolderPath = url.path
        save()
    }

    /// One-click destinations in folders synced by iCloud Drive, Google
    /// Drive and other cloud apps. Hidden when none are installed.
    @ViewBuilder
    private var cloudFolderMenu: some View {
        let suggestions = CloudFolders.suggestions()
        if !suggestions.isEmpty {
            Menu("Cloud folder") {
                ForEach(suggestions) { suggestion in
                    Button(suggestion.name) { useCloudFolder(suggestion) }
                }
            }
            .fixedSize()
        }
    }

    private func useCloudFolder(_ suggestion: CloudFolders.Suggestion) {
        try? FileManager.default.createDirectory(at: suggestion.url, withIntermediateDirectories: true)
        config.integrations.exportFolderPath = suggestion.url.path
        save()
    }

    private func chooseFolder(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
