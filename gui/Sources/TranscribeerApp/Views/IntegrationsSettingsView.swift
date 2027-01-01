import AppKit
import SwiftUI

/// Settings tab for post-pipeline integrations: Obsidian, clipboard, file export.
struct IntegrationsSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void

    var body: some View {
        Form {
            // MARK: Obsidian
            Section {
                Toggle("Auto-import to Obsidian", isOn: Binding(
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
                Text("The Obsidian plugin polls your session folder and imports notes automatically. "
                    + "The vault path is validated when a recording finishes.")
                    .foregroundStyle(.secondary)
            }

            // MARK: Meeting notes folder
            Section {
                Toggle("Export meeting notes to a folder", isOn: Binding(
                    get: { config.integrations.exportFolderEnabled },
                    set: { config.integrations.exportFolderEnabled = $0; save() }
                ))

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
                Text("Meeting Notes Folder & Backup")
            } footer: {
                Text("Writes YYYY-MM-DD-<name>-summary.md and -transcript.md (plus -audio.m4a when "
                    + "included) after each recording, re-transcribe and re-summarize. Older exports of "
                    + "the same session are replaced. Pick an iCloud Drive or Google Drive folder to back "
                    + "up your meetings — the provider's app uploads them. Meeting audio may be subject "
                    + "to your company's data policy.")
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
                Text("Pastes the selected content into the system clipboard when the pipeline finishes. "
                    + "If both are enabled, the transcript overwrites the summary.")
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
                Text("File Export")
            } footer: {
                Text("Automatically writes subtitle files alongside the transcript when a recording finishes.")
                    .foregroundStyle(.secondary)
            }

            // MARK: AI assistants
            AgentIndexSettingsSection(config: $config, save: save)
            MCPSettingsSection()
        }
        .formStyle(.grouped)
        .padding(.top, 8)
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
