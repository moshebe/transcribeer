import SwiftUI

/// Pipeline page: what runs after a recording, how many jobs run at once,
/// and what starts or enriches a recording.
struct PipelineSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void
    var onboardingState: OnboardingState?
    var isInUse: (URL) -> Bool = { _ in false }

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            afterRecordingSection
            ConcurrencySettingsSection(config: $config, save: save)
            ScheduledTranscriptionSection(config: $config, save: save)
            AutoRecordSettingsSection(config: $config, save: save)
            whileRecordingSection
            ZoomEnricherSection(config: $config, save: save)
            CalendarEnricherSection(config: $config, save: save, isInUse: isInUse)
            if onboardingState != nil {
                AdvancedSettingsSection {
                    LabeledContent {
                        Button("Run Setup Again…") {
                            onboardingState?.resetForRerun()
                            openWindow(id: "onboarding")
                        }
                    } label: {
                        Text("Setup assistant")
                        Text("Check permissions and model downloads again.")
                    }
                }
            }
        }
        .settingsForm()
    }

    // MARK: - After a recording

    private var afterRecordingSection: some View {
        Section {
            Toggle("Transcribe", isOn: Binding(
                get: { config.pipelineMode != "record-only" },
                set: { enabled in
                    config.pipelineMode = enabled ? "record+transcribe" : "record-only"
                    save()
                },
            ))
            Toggle("Summarize", isOn: Binding(
                get: { config.pipelineMode == "record+transcribe+summarize" },
                set: { enabled in
                    config.pipelineMode = enabled ? "record+transcribe+summarize" : "record+transcribe"
                    save()
                },
            ))
            .disabled(config.pipelineMode == "record-only")
            Toggle(isOn: Binding(
                get: { config.promptOnStop },
                set: { config.promptOnStop = $0; save() },
            )) {
                Text("Ask first")
                Text("Ask what to do after each recording, instead of starting these steps.")
            }
            Stepper(
                value: Binding(
                    get: { config.longRecordingThresholdMinutes },
                    set: { config.longRecordingThresholdMinutes = max(0, $0); save() },
                ),
                in: 0...300,
                step: 5,
            ) {
                SettingsValueLabel(
                    title: "Confirm long recordings",
                    detail: "Ask before a summary of a recording longer than this. 0 means never ask.",
                    value: config.longRecordingThresholdMinutes == 0
                        ? "Never"
                        : "\(config.longRecordingThresholdMinutes) min",
                )
            }
        } header: {
            Text("After a recording")
        }
    }

    // MARK: - While recording

    private var whileRecordingSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { config.keepScreenAwakeWhileRecording },
                set: { config.keepScreenAwakeWhileRecording = $0; save() },
            )) {
                Text("Keep the screen awake")
                Text("The display and the Mac do not sleep during a recording. Starts with the next recording.")
            }
        } header: {
            Text("While recording")
        }
    }
}
