import SwiftUI
import TranscribeerCore
import TranscribeerSessions

/// Top of the session page: the editable name, one line of facts and where
/// the transcript and the summary were made.
struct SessionHeaderView: View {
    let detail: SessionDetail
    @Binding var name: String
    /// Return was pressed in the name field.
    let onSubmitName: () -> Void
    let onTranscribe: (SessionDetailView.TranscribeRequest) -> Void

    @State private var showUsage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Session name", text: $name)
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            if let usage = detail.transcriptionUsage {
                GridRow { Text("Transcript"); PipelineUsageBadges(usage: usage) }
            }
            if let usage = detail.summarizationUsage {
                GridRow { Text("Summary"); PipelineUsageBadges(usage: usage) }
            }
        }
        .padding(16)
    }
}
