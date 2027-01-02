import AppKit
import SwiftUI

/// The "Find calendar event" popover: access, the events near the recording
/// (best match first), and the actions on the chosen event.
struct CalendarSuggestionsPanel: View {
    @Bindable var model: SessionCalendarModel

    @State private var otherDay = Date()

    static let privacySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars",
    )
    static let internetAccountsURL = URL(
        string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension",
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.phase {
            case .idle, .loading:
                ProgressView("Reading the calendar…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            case .askPermission:
                permissionRequest
            case .denied:
                accessDenied
            case .loaded:
                loaded
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    // MARK: - Access

    private var permissionRequest: some View {
        PanelMessage(
            title: "Find the Calendar Event",
            detail: "Transcribeer reads your calendars in the macOS Calendar app to find the meeting at the time "
                + "of this recording. The calendar data stays on this Mac, except the title, names and agenda "
                + "that you send to the summary.",
        ) {
            Button("Allow Calendar Access") { Task { await model.allowAccess() } }
                .buttonStyle(.borderedProminent)
        }
        .frame(minHeight: 200)
    }

    private var accessDenied: some View {
        PanelMessage(
            title: "No Calendar Access",
            detail: "To find the event, open System Settings, then Privacy & Security, then Calendars, "
                + "and set Transcribeer to Full Access. Then try again.",
        ) {
            if let url = Self.privacySettingsURL {
                Button("Open System Settings") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.borderedProminent)
            }
            Button("Try Again") { Task { await model.open() } }
        }
        .frame(minHeight: 200)
    }

    // MARK: - Events

    @ViewBuilder
    private var loaded: some View {
        if model.event != nil, !model.showsEventList {
            CalendarChoiceBar(model: model)
        } else {
            eventChooser
        }
    }

    /// The list: why the first one is suggested, the events, and the search controls.
    @ViewBuilder
    private var eventChooser: some View {
        if let event = model.event {
            HStack {
                Text("Chosen: \(event.title.isEmpty ? "Untitled event" : event.title)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Keep This Event") { model.showEventList(false) }
                    .controlSize(.small)
            }
            Divider()
        } else if let undo = model.undo {
            undoRow(undo)
        }
        if model.suggestions.isEmpty {
            noEvents
        } else {
            if let verdict = model.verdict {
                Text(verdict.reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            eventList
        }
        Divider()
        scopeControls
    }

    private func undoRow(_ undo: SessionCalendarModel.Undo) -> some View {
        HStack {
            Text("The match was removed.").foregroundStyle(.secondary)
            Spacer()
            Button(undo.label) { model.undoLast() }
        }
        .font(.callout)
    }

    private var eventList: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    CalendarSuggestionRow(
                        suggestion: suggestion,
                        isSuggested: index == 0 && model.verdict?.isSuggested == true,
                        isChosen: model.event == suggestion.event,
                        showOverlap: !model.scope.isDay,
                        guestName: { model.name(email: $0, name: $1) },
                    ) { model.pick(suggestion) }
                }
            }
        }
        .frame(maxHeight: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var noEvents: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(noEventsTitle).font(.headline)
            Text("Search a wider time, or another day if the recording date is not the meeting date.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if !model.hasGoogleAccount {
                GoogleAccountHint(settingsURL: Self.internetAccountsURL)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var noEventsTitle: String {
        switch model.scope {
        case .near: "No events near the recording time"
        case .wide: "No events within 4 hours of the recording"
        case .day: "No events on this day"
        }
    }

    private var scopeControls: some View {
        HStack(spacing: 8) {
            if model.scope == .near {
                Button("Search ±4 Hours") { Task { await model.load(scope: .wide) } }
            } else {
                Button("Recording Time") { Task { await model.load(scope: .near) } }
            }
            Spacer()
            DatePicker("Another day", selection: $otherDay, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
                .fixedSize()
            Button("Show Day") { Task { await model.load(scope: .day(otherDay)) } }
        }
        .controlSize(.small)
        .onAppear { otherDay = model.recording.start }
    }
}

// MARK: - Chosen event

/// The event now saved with the session, with its actions and offers.
private struct CalendarChoiceBar: View {
    @Bindable var model: SessionCalendarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(
                    model.stage == .user ? "Chosen event" : "Matched automatically",
                    systemImage: "checkmark.circle.fill",
                )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                if let undo = model.undo { Button(undo.label) { model.undoLast() } }
                Button("Remove Match", role: .destructive) { model.removeMatch() }
            }
            .controlSize(.small)
            if let event = model.event {
                DirectionalParagraph(text: event.title.isEmpty ? "Untitled event" : event.title, font: .headline)
            }
            if let title = model.nameOffer { nameOffer(title) }
            if model.offerAutoMatch { autoMatchOffer }
            Button("Choose Another Event") { model.showEventList(true) }
                .controlSize(.small)
        }
    }

    private func nameOffer(_ title: String) -> some View {
        OfferBox(text: "Use the event title “\(title)” as the meeting title? Your name stays until you say so.") {
            Button("Keep My Name") { model.dismissNameOffer() }
            Button("Use Title") { model.acceptNameOffer() }.buttonStyle(.borderedProminent)
        }
    }

    private var autoMatchOffer: some View {
        OfferBox(text: "Match new recordings to calendar events automatically? You can change this in Settings.") {
            Button("Not Now") { model.answerAutoMatchOffer(enable: false) }
            Button("Turn On") { model.answerAutoMatchOffer(enable: true) }.buttonStyle(.borderedProminent)
        }
    }
}

/// A question with its buttons, in a light box.
struct OfferBox<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); actions }.controlSize(.small)
        }
        .padding(10)
        .pageCard()
    }
}

/// Steps to add a Google account to the Calendar app.
private struct GoogleAccountHint: View {
    let settingsURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No Google account in Calendar").font(.callout.weight(.semibold))
            Text("To see your Google Calendar events: open System Settings, then Internet Accounts, then Google. "
                + "Sign in and turn on Calendars. The events then show here.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let settingsURL {
                Button("Open Internet Accounts") { NSWorkspace.shared.open(settingsURL) }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pageCard()
    }
}
