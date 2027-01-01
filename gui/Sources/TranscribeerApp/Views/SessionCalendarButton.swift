import SwiftUI

/// The header button: "Find calendar event" without a match, the event title
/// with one. It opens `CalendarSuggestionsPanel`. Works for every session,
/// old ones too, and also when the automatic match is off.
struct SessionCalendarButton: View {
    @Bindable var model: SessionCalendarModel
    /// In the stacked form of the header's fact line: no inset, so the button
    /// lines up with the lines above and under it.
    var isStacked = false
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.event == nil ? "calendar.badge.plus" : "calendar")
                Text(Self.title(for: model.event))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: 260, alignment: .leading)
        }
        .buttonStyle(CalendarButtonStyle(isStacked: isStacked))
        .help(model.event == nil ? "Find the calendar event of this recording" : "Change or remove the calendar event")
        .accessibilityLabel(model.event.map { "Calendar event: \($0.title)" } ?? "Find calendar event")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            CalendarSuggestionsPanel(model: model)
                .task { await model.open() }
        }
    }

    static func title(for event: CalendarEvent?) -> String {
        guard let event else { return "Find calendar event" }
        return event.title.isEmpty ? "Untitled event" : event.title
    }
}

/// `.accessoryBar` in the one-line header, `.borderless` (no inset) when stacked.
private struct CalendarButtonStyle: PrimitiveButtonStyle {
    let isStacked: Bool

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if isStacked {
            Button(configuration).buttonStyle(.borderless)
        } else {
            Button(configuration).buttonStyle(.accessoryBar)
        }
    }
}
