import SwiftUI

/// Settings tab for what happens to old recordings on this Mac.
struct StorageSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void

    var body: some View {
        Form {
            Section {
                Toggle("Clean up old recordings automatically", isOn: Binding(
                    get: { config.retention.enabled },
                    set: { config.retention.enabled = $0; save() }
                ))

                Stepper(
                    "After \(config.retention.days) day\(config.retention.days == 1 ? "" : "s")",
                    value: Binding(
                        get: { config.retention.days },
                        set: { config.retention.days = $0; save() }
                    ),
                    in: 1...365
                )
                .disabled(!config.retention.enabled)

                Toggle("Delete audio", isOn: Binding(
                    get: { config.retention.deleteAudio },
                    set: { config.retention.deleteAudio = $0; save() }
                ))
                .disabled(!config.retention.enabled)

                Toggle("Delete transcript", isOn: Binding(
                    get: { config.retention.deleteTranscript },
                    set: { config.retention.deleteTranscript = $0; save() }
                ))
                .disabled(!config.retention.enabled)
            } header: {
                Text("Old recordings")
            } footer: {
                Text("Files go to the Trash. Summaries, outlines and notes always stay. An outline can name people and "
                    + "decisions. Audio goes only after it has "
                    + "a transcript or a summary, and a transcript only after it has a summary. "
                    + "For a copy first, see Integrations, Notes folder and backup.")
                    .foregroundStyle(.secondary)
            }
        }
        .settingsForm()
    }
}
