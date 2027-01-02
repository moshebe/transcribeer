import SwiftUI
import TranscribeerCore
import TranscribeerSessions

/// Top of the session page: the editable name, one line of facts and where
/// the transcript and the summary were made.
struct SessionHeaderView: View {
    let detail: SessionDetail
    /// The session folder, for the calendar event and the invited people.
    let folder: URL
    var calendarHooks = SessionCalendarHooks()
    @Binding var name: String
    /// Return was pressed in the name field.
    let onSubmitName: () -> Void
    let onTranscribe: (SessionDetailView.TranscribeRequest) -> Void

    @State private var showUsage = false
    @State private var calendar: SessionCalendarModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Meeting title", text: $name)
                .textFieldStyle(.plain)
                .font(.title.weight(.semibold))
                .onSubmit(onSubmitName)
                // A Hebrew title reads and aligns right to left.
                .environment(\.layoutDirection, TextDirection.paragraphDirection(name))

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { facts(separator: true) }
                VStack(alignment: .leading, spacing: 2) { facts(separator: false) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            provenance

            if let calendar, calendar.event != nil || !calendar.people.isEmpty {
                SessionMeetingContextCard(model: calendar)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: makeCalendarModel)
        .onChange(of: folder) { _, _ in makeCalendarModel() }
        // A rename or an automatic match (recording stop) changes meta.json.
        .onChange(of: detail.name) { _, _ in calendar?.reload() }
        // A rename or a join of people, from any window.
        .onReceive(NotificationCenter.default.publisher(for: PeopleDirectory.didChangeNotification)) { _ in
            calendar?.reload()
        }
    }

    private func makeCalendarModel() {
        calendar = SessionCalendarModel(folder: folder, hooks: calendarHooks)
    }

    @ViewBuilder
    private func facts(separator: Bool) -> some View {
        Text(detail.date + (detail.duration.isEmpty ? "" : " · \(detail.duration)"))
        if let language = detail.detectedLanguage {
            if separator { dot }
            DetectedLanguageChip(language: language, onTranscribe: onTranscribe)
        }
        if !detail.participants.isEmpty {
            if separator { dot }
            SessionParticipantsRow(participants: detail.participants)
        }
        if let calendar {
            if separator { dot }
            SessionCalendarButton(model: calendar, isStacked: !separator)
        }
    }

    private var dot: some View {
        Text("·").accessibilityHidden(true)
    }

    /// Opens the models, tokens and cost of the last runs.
    @ViewBuilder
    private var provenance: some View {
        if let line = SessionProvenance.line(
            transcription: detail.transcriptionUsage,
            summary: detail.summarizationUsage,
        ) {
            Button {
                showUsage.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(line)
                    Image(systemName: "info.circle").imageScale(.small)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .help("Show the model, tokens and cost")
            .popover(isPresented: $showUsage, arrowEdge: .bottom) { usageDetails }
        }
    }

    private var usageDetails: some View {
        SessionUsageGrid(detail: detail)
    }
}

// MARK: - Usage details

/// The model, tokens, cost and time of each AI run of the session.
struct SessionUsageGrid: View {
    let detail: SessionDetail

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            if let usage = detail.transcriptionUsage {
                GridRow { Text("Transcript"); PipelineUsageBadges(usage: usage) }
            }
            if let usage = detail.summarizationUsage {
                GridRow { Text("Summary"); PipelineUsageBadges(usage: usage) }
            }
            if let usage = detail.outlineUsage {
                GridRow { Text("Outline"); PipelineUsageBadges(usage: usage) }
            }
        }
        .padding(16)
    }
}
