import SwiftUI

/// Pipeline-page section: start and stop a recording when a meeting starts
/// and ends, and the apps that may start one.
struct AutoRecordSettingsSection: View {
    @Binding var config: AppConfig
    let save: () -> Void

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { config.meetingAutoRecord },
                set: { config.meetingAutoRecord = $0; save() },
            )) {
                Text("Record meetings automatically")
                Text("Starts when the microphone is in use in a meeting app, and stops when the meeting ends.")
            }
            Stepper(
                value: Binding(
                    get: { config.meetingAutoRecordDelay },
                    set: { config.meetingAutoRecordDelay = max(0, $0); save() },
                ),
                in: 0...60,
            ) {
                SettingsValueLabel(
                    title: "Countdown",
                    detail: "A notification with Cancel shows during the countdown.",
                    value: "\(config.meetingAutoRecordDelay) s",
                )
            }
            .disabled(!config.meetingAutoRecord)
            ForEach(MeetingDetector.defaultMeetingApps, id: \.bundleID) { app in
                Toggle(app.displayName, isOn: appBinding(app.bundleID))
                    .disabled(!config.meetingAutoRecord)
            }
        } header: {
            Text("Automatic recording")
        } footer: {
            Text("Only the selected apps start a recording. The other apps show a notification. "
                + "Slack counts only during a huddle.")
                .foregroundStyle(.secondary)
        }
    }

    private func appBinding(_ bundleID: String) -> Binding<Bool> {
        Binding(
            get: { config.meetingAutoRecordApps.contains(bundleID) },
            set: { enabled in
                if enabled {
                    config.meetingAutoRecordApps.insert(bundleID)
                } else {
                    config.meetingAutoRecordApps.remove(bundleID)
                }
                save()
            },
        )
    }
}
