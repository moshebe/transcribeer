import SwiftUI
import TranscribeerCore

/// Single row in the history sidebar. Renders the session name, a compact
/// date/time + language line, and the three artifact glyphs (audio,
/// transcript, summary) that tell users at a glance which pipeline stages
/// have run for the session. Extracted from `HistoryView` so the host file
/// stays under SwiftLint's file-length cap.
struct SessionRow: View {
    let session: Session
    /// Position in the processing queue, when the session waits there.
    var queuePosition: Int?
    /// Why the row matches the History search, when the match is in the
    /// session content and not in the title.
    var matchSnippet: HistorySearchSnippet?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                DirectionalText(session.name)
                    .font(.system(size: 13, weight: session.isUntitled ? .regular : .semibold))
                    .foregroundStyle(session.isUntitled ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                artifactIcons
            }

            if let matchSnippet {
                Text(Self.attributed(matchSnippet))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            // Always show the date/time line. Named sessions (e.g. Zoom
            // meetings auto-named "Pytorq - Daily") would otherwise collapse
            // to just the title, making multiple instances of a recurring
            // meeting visually indistinguishable in the sidebar.
            HStack(spacing: 4) {
                Text(SessionDateFormatter.sidebarLine(for: session))
                if let badge = languageBadge {
                    chip(badge)
                }
                if let queuePosition {
                    chip("QUEUED #\(queuePosition)")
                        .help("Waiting to be processed")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            if !session.tags.isEmpty { tagLine }

            if !session.snippet.isEmpty {
                DirectionalText(session.snippet)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .italic()
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    /// Up to `maxTags` tags, then how many more.
    private var tagLine: some View {
        HStack(spacing: 4) {
            ForEach(session.tags.prefix(Self.maxTags), id: \.self) { TagChip(name: $0) }
            if session.tags.count > Self.maxTags {
                Text("+\(session.tags.count - Self.maxTags)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tags: \(session.tags.joined(separator: ", "))")
    }

    private static let maxTags = 3

    /// Snippet text with the matched part in bold, primary colour.
    private static func attributed(_ snippet: HistorySearchSnippet) -> AttributedString {
        var match = AttributedString(snippet.match)
        match.font = .system(size: 11, weight: .bold)
        match.foregroundColor = .primary
        return AttributedString(snippet.prefix) + match + AttributedString(snippet.suffix)
    }

    /// Small glyph trio on the right of each row showing which artifacts
    /// exist for the session: audio, transcript, summary. A dimmed glyph
    /// means the artifact is missing — so users can see at a glance whether
    /// a session still needs transcribing or summarizing.
    @ViewBuilder
    private var artifactIcons: some View {
        HStack(spacing: 4) {
            if let failure = session.lastFailure {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.red)
                    .help("\(failure.title): \(failure.message)")
                    .accessibilityLabel(failure.title)
            }
            artifactIcon(
                systemName: "waveform",
                present: session.hasAudio,
                help: session.hasAudio ? "Audio recorded" : "No audio"
            )
            artifactIcon(
                systemName: "text.alignleft",
                present: session.hasTranscript,
                help: session.hasTranscript ? "Transcript available" : "Not transcribed"
            )
            artifactIcon(
                systemName: "sparkles",
                present: session.hasSummary,
                help: session.hasSummary ? "Summary available" : "Not summarized"
            )
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .tracking(0.5)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.15), in: Capsule())
    }

    private func artifactIcon(systemName: String, present: Bool, help: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(present ? Color.accentColor : Color.secondary.opacity(0.35))
            .help(help)
            .accessibilityLabel(help)
    }

    private var languageBadge: String? {
        session.language.flatMap { TranscriptionLanguage.from($0).badgeText }
    }
}
