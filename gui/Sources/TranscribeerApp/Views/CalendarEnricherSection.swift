import AppKit
import SwiftUI

/// Pipeline-tab section for the calendar enricher. Turning it on asks for
/// calendar access; if access is denied the toggle turns back off and the
/// section links to System Settings.
struct CalendarEnricherSection: View {
    @Binding var config: AppConfig
    let save: () -> Void
    /// The pipeline still writes this session: the match of past meetings skips it.
    var isInUse: (URL) -> Bool = { _ in false }

    @State private var showsPastMatch = false
    @State private var authorized = CalendarEventReader.isAuthorized
    @State private var calendarNamesText = ""
    /// The toggle's latest state, so a slow access request does not undo a later switch-off.
    @State private var wantsEnabled = false

    private static let privacySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars",
    )

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { config.calendarEnricherEnabled },
                set: { setEnabled($0) },
            )) {
                Text("Match recordings to calendar events")
                Text("Saves the event title and attendees with the meeting.")
            }
            if config.calendarEnricherEnabled || CalendarEventReader.isDenied {
                accessRow
            }
            TextField("Calendars to search", text: $calendarNamesText, prompt: Text("All calendars"))
                .onSubmit(saveCalendarNames)
                .disabled(!config.calendarEnricherEnabled)
            LabeledContent {
                Button("Match Past Meetings…") { showsPastMatch = true }
                    .disabled(!authorized)
                    .help(authorized ? "Shows the matches first" : "Allow calendar access first")
            } label: {
                Text("Past meetings")
                Text("Find the calendar events of older recordings, with their people.")
            }
        } header: {
            Text("Calendar")
        } footer: {
            Text("The event title becomes the meeting name, unless you named it yourself. "
                + "Calendars: names as Calendar shows them, with commas between them.")
                .foregroundStyle(.secondary)
        }
        .onAppear {
            authorized = CalendarEventReader.isAuthorized
            wantsEnabled = config.calendarEnricherEnabled
            calendarNamesText = config.calendarNames.joined(separator: ", ")
        }
        .onDisappear(perform: saveCalendarNames)
        .sheet(isPresented: $showsPastMatch) {
            PastMeetingsSheet(model: PastMeetingsModel(
                sessionsDir: config.sessionsDir,
                events: CalendarEnricher.eventsSource(for: config),
                isInUse: isInUse,
            ))
        }
    }

    // MARK: - Access

    @ViewBuilder private var accessRow: some View {
        HStack {
            SettingsStatusIcon(
                kind: authorized ? .ok : .warning,
                accessibilityLabel: authorized ? "Calendar access granted" : "No calendar access",
            )
            Text(authorized ? "Calendar access granted" : "No calendar access")
            Spacer()
            if !authorized, let url = Self.privacySettingsURL {
                Button("Open System Settings") { NSWorkspace.shared.open(url) }
            }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        wantsEnabled = enabled
        guard enabled else {
            config.calendarEnricherEnabled = false
            save()
            return
        }
        Task { @MainActor in
            let granted = await CalendarEventReader.shared.requestAccess()
            authorized = granted
            guard wantsEnabled else { return }
            config.calendarEnricherEnabled = granted
            save()
        }
    }

    private func saveCalendarNames() {
        let names = calendarNamesText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard names != config.calendarNames else { return }
        config.calendarNames = names
        save()
    }
}
