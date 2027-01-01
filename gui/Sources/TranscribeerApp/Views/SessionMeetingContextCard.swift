import SwiftUI
import TranscribeerSessions

/// The meeting context on the session page: the calendar event's time,
/// organizer, location, invited people (editable) and agenda, and what the
/// next summary gets from them. Invited people are not the `participants`
/// the app saw in the call: an invitation does not prove who joined.
struct SessionMeetingContextCard: View {
    @Bindable var model: SessionCalendarModel

    @State private var agendaExpanded = false
    @State private var previewExpanded: Bool
    @State private var confirmSummary = false

    init(model: SessionCalendarModel, previewExpanded: Bool = false) {
        self.model = model
        _previewExpanded = State(initialValue: previewExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading
            if let event = model.event {
                facts(event)
            }
            InvitedPeopleView(model: model)
            if let agenda = model.event?.agenda, !agenda.isEmpty {
                agendaView(agenda)
            }
            if model.event != nil {
                Divider()
                summaryControls
            }
        }
        .padding(14)
        .pageCard()
        .confirmationDialog("Summarize again with the calendar context?", isPresented: $confirmSummary) {
            Button("Summarize Again") { model.summarizeAgain() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This makes a new summary with the default options. A paid model costs money. "
                + "You can restore the current summary later.")
        }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline) {
            Label("Meeting context", systemImage: "calendar")
                .font(.headline)
            if model.stage == .start || model.stage == .stop {
                Text("matched automatically").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let undo = model.undo {
                Button(undo.label) { model.undoLast() }.controlSize(.small)
            }
        }
    }

    private func facts(_ event: CalendarEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Self.eventLine(event))
                .foregroundStyle(.secondary)
            if let organizer = Self.organizer(event) {
                Text("Organizer: \(organizer)").foregroundStyle(.secondary)
            }
            if let location = event.location, !location.isEmpty {
                Label(location, systemImage: "mappin.and.ellipse")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    private func agendaView(_ agenda: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Agenda").font(.callout.weight(.semibold))
            DirectionalParagraph(text: agenda, font: .callout, lineLimit: agendaExpanded ? nil : 4)
                .textSelection(.enabled)
            if agenda.count > 240 || agenda.filter(\.isNewline).count > 3 {
                Button(agendaExpanded ? "Show Less" : "Show More") { agendaExpanded.toggle() }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    private var summaryControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Use in summary", isOn: Binding(
                    get: { model.inSummary },
                    set: { model.setInSummary($0) },
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                Spacer()
                if model.offerSummarizeAgain {
                    Button("Summarize Again…") { confirmSummary = true }
                        .controlSize(.small)
                }
            }
            Text(model.inSummary
                ? "The next summary gets the event title, the names of the invited people and the agenda. "
                    + "Email addresses are never sent."
                : "The next summary does not get the calendar event.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.inSummary, let preview = model.summaryPreview {
                DisclosureGroup("What the summary gets", isExpanded: $previewExpanded) {
                    // Not monospaced: Hebrew reads badly in a fixed-width font.
                    Text(preview)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.background, in: RoundedRectangle(cornerRadius: 6))
                }
                .font(.callout)
            }
        }
    }

    // MARK: - Text

    private static let intervalFormatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    /// "Nov 2, 2026, 10:00 – 10:30 · Work".
    static func eventLine(_ event: CalendarEvent) -> String {
        var parts = [event.isAllDay ? "All day" : intervalFormatter.string(from: event.start, to: event.end)]
        if !event.calendarTitle.isEmpty { parts.append(event.calendarTitle) }
        return parts.joined(separator: " · ")
    }

    /// The organizer's name, else the part of the email before the @.
    static func organizer(_ event: CalendarEvent) -> String? {
        if let name = event.organizerName, !name.isEmpty, !name.contains("@") { return name }
        return event.organizerEmail.flatMap { $0.split(separator: "@").first.map(String.init) }
    }
}
