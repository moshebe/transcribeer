import SwiftUI

/// One event in the "Find calendar event" list: title, time, how much it
/// covers the recording, calendar and guests. Clicking it picks it.
struct CalendarSuggestionRow: View {
    let suggestion: CalendarSuggestion
    let isSuggested: Bool
    let isChosen: Bool
    /// Off for another day, where the recording time means nothing.
    let showOverlap: Bool
    let onPick: () -> Void

    private var event: CalendarEvent { suggestion.event }

    var body: some View {
        Button(action: onPick) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    DirectionalParagraph(
                        text: event.title.isEmpty ? "Untitled event" : event.title,
                        font: .body.weight(.semibold),
                    )
                    badges
                }
                Text(Self.timeLine(suggestion, showOverlap: showOverlap))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let guests = Self.guests(event) {
                    // The count is its own text, so a Hebrew name list keeps "and 2 more" at its end.
                    HStack(spacing: 4) {
                        Image(systemName: "person.2").accessibilityHidden(true)
                        Text(guests.names).lineLimit(1)
                        if guests.more > 0 { Text("and \(guests.more) more").fixedSize() }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            isChosen ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.35)),
            in: RoundedRectangle(cornerRadius: 8),
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isChosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator)),
        )
        .opacity(suggestion.group == .declined || suggestion.group == .allDay ? 0.7 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityHint(isChosen ? "The chosen event" : "Picks this event for the session")
    }

    @ViewBuilder
    private var badges: some View {
        if isChosen { Badge(text: "Chosen", tint: .accentColor) }
        if isSuggested, !isChosen { Badge(text: "Suggested", tint: .green) }
        if suggestion.group == .declined { Badge(text: "Declined", tint: .secondary) }
        if suggestion.group == .allDay { Badge(text: "All day", tint: .secondary) }
    }

    // MARK: - Text

    private static let timeFormatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dayFormatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    /// "10:00 – 10:30 · covers 90% (27 min) · Work".
    static func timeLine(_ suggestion: CalendarSuggestion, showOverlap: Bool) -> String {
        let event = suggestion.event
        var parts: [String] = []
        if event.isAllDay {
            parts.append("All day")
        } else {
            let formatter = showOverlap ? timeFormatter : dayFormatter
            parts.append(formatter.string(from: event.start, to: event.end))
        }
        if showOverlap, !event.isAllDay {
            parts.append(suggestion.overlap > 0
                ? "covers \(CalendarSuggestions.percent(suggestion.overlapShare)) of the recording "
                    + "(\(CalendarSuggestions.minutes(suggestion.overlap)))"
                : CalendarSuggestions.gapText(suggestion))
        }
        if !event.calendarTitle.isEmpty { parts.append(event.calendarTitle) }
        return parts.joined(separator: " · ")
    }

    /// The first three guests ("Dana Levi, Sam Cohen, Omer Tal") and how many
    /// more, or `nil` with no guests. A guest with only an email shows the
    /// part before the @.
    static func guests(_ event: CalendarEvent) -> (names: String, more: Int)? {
        let names = event.attendees.compactMap { attendee -> String? in
            if let name = attendee.name, !name.isEmpty, !name.contains("@") { return name }
            return attendee.email.flatMap { $0.split(separator: "@").first.map(String.init) }
        }
        guard !names.isEmpty else { return nil }
        return (names.prefix(3).joined(separator: ", "), max(0, names.count - 3))
    }
}

/// A small colored word next to a title.
struct Badge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(tint.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

/// A full-width line or paragraph on the side of its own script: a Hebrew
/// title or agenda on the right, an English one on the left.
struct DirectionalParagraph: View {
    let text: String
    var font: Font = .body
    var lineLimit: Int? = 1

    var body: some View {
        let direction = TextDirection.paragraphDirection(text)
        Text(text)
            .font(font)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .environment(\.layoutDirection, direction)
            .frame(maxWidth: .infinity, alignment: direction == .rightToLeft ? .trailing : .leading)
    }
}
