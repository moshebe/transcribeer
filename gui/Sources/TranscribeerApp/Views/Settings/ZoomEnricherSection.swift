import SwiftUI

/// Pipeline-page section: read the topic and the participants of a Zoom
/// meeting while it is recorded.
struct ZoomEnricherSection: View {
    @Binding var config: AppConfig
    let save: () -> Void

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { config.zoomEnricherEnabled },
                set: { config.zoomEnricherEnabled = $0; save() },
            )) {
                Text("Read Zoom meeting details")
                Text("The topic and the participants. Needs Accessibility access.")
            }
            Stepper(
                value: Binding(
                    get: { config.maxMeetingParticipants },
                    set: { config.maxMeetingParticipants = max(0, $0); save() },
                ),
                in: 0...200,
            ) {
                SettingsValueLabel(
                    title: "Skip meetings with more participants than",
                    value: "\(config.maxMeetingParticipants)",
                )
            }
            .disabled(!config.zoomEnricherEnabled)
        } header: {
            Text("Meeting names and people")
        } footer: {
            Text("Zoom gives the names only while its Participants panel is open.")
                .foregroundStyle(.secondary)
        }
    }
}
