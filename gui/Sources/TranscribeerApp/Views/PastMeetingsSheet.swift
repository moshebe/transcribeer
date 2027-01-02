import SwiftUI

/// "Match Past Meetings…": the calendar events found for older recordings.
/// Clear matches are on; a match with a doubt is off and says why. Nothing is
/// saved before the button, and the last step has an undo.
struct PastMeetingsSheet: View {
    @State var model: PastMeetingsModel

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Match Past Meetings")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content
            buttons
        }
        .padding(20)
        .frame(width: 600, height: 560)
        .task { await model.start() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .scanning:
            ProgressView("Looking in your calendar…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noAccess:
            ContentUnavailableView(
                "No Calendar Access",
                systemImage: "calendar.badge.exclamationmark",
                description: Text("Allow calendar access in System Settings, then open this again."),
            )
        case .ready:
            Text(PastMeetingsText.summary(model.scan))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.scan.matches.isEmpty {
                Spacer()
            } else {
                list
            }
        case let .done(count):
            ContentUnavailableView(
                PastMeetingsText.done(count),
                systemImage: "checkmark.circle",
                description: Text("Each meeting now has its event and the invited people. "
                    + "You can change or remove an event on the meeting page."),
            )
        }
    }

    private var list: some View {
        List(model.scan.matches) { match in
            Toggle(isOn: Binding(
                get: { model.picked.contains(match.id) },
                set: { isOn in
                    if isOn { model.picked.insert(match.id) } else { model.picked.remove(match.id) }
                },
            )) {
                PastMatchRow(match: match)
            }
            .toggleStyle(.checkbox)
            .padding(.vertical, 3)
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
    }

    private var buttons: some View {
        HStack {
            if case let .done(count) = model.phase, count > 0 {
                Button("Undo") { Task { await model.undo() } }
            }
            Spacer()
            switch model.phase {
            case .ready where !model.scan.matches.isEmpty:
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(PastMeetingsText.button(model.picked.count)) { model.apply() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.picked.isEmpty)
            case .scanning:
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            default:
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// The event title, then when it was and the recording it goes to.
private struct PastMatchRow: View {
    let match: CalendarPastMatch.Match

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                DirectionalText(match.event.title.isEmpty ? "Untitled event" : match.event.title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                if let doubt = match.doubt { Badge(text: doubt, tint: .orange) }
            }
            Text(PastMeetingsText.time(match))
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(PastMeetingsText.recording(match))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Strings of the sheet, kept apart so tests can check them.
enum PastMeetingsText {
    private static let formatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func summary(_ scan: CalendarPastMatch.Scan) -> String {
        let count = scan.matches.count
        let found = (count == 1 ? "1 meeting has" : "\(count) meetings have") + " a calendar event at the same time. "
            + "Check the list, then save. A name that you wrote stays."
        var parts = [count == 0 ? "No calendar event was found for the older meetings." : found]
        if scan.withoutEvent > 0 { parts.append("No event at the time of \(meetings(scan.withoutEvent)).") }
        if scan.withoutTime > 0 { parts.append("No recording time in \(meetings(scan.withoutTime)).") }
        return parts.joined(separator: " ")
    }

    /// "Nov 2, 2026, 10:00 – 10:30 · 4 people".
    static func time(_ match: CalendarPastMatch.Match) -> String {
        let people = match.event.attendees.count
        return formatter.string(from: match.event.start, to: match.event.end)
            + " · " + (people == 1 ? "1 person" : "\(people) people")
    }

    /// The name stays, or the event title replaces it. The marks keep a Hebrew
    /// name apart from the English words.
    static func recording(_ match: CalendarPastMatch.Match) -> String {
        let name = "\u{2068}\(match.name)\u{2069}"
        return match.newName == nil ? "Recording: \(name)" : "Recording: \(name), gets the event title as its name"
    }

    static func button(_ count: Int) -> String {
        count == 1 ? "Match 1 Meeting" : "Match \(count) Meetings"
    }

    static func done(_ count: Int) -> String {
        count == 1 ? "1 meeting matched" : "\(count) meetings matched"
    }

    private static func meetings(_ count: Int) -> String {
        count == 1 ? "1 meeting" : "\(count) meetings"
    }
}
