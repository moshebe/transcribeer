import SwiftUI
import TranscribeerSessions

/// The outline of a session under its tags: a one-line header with the
/// counts, and, when open, the topics and action items with their times.
/// A click on a time opens the transcript there and moves the player.
/// Suggested tags show as chips; a click adds one. An AI suggestion never
/// becomes a tag without that click.
struct SessionOutlinePanel: View {
    let loaded: SessionOutline.Loaded
    /// Suggestions that are not a tag of the session and not removed.
    let suggestedTags: [String]
    let onSeek: (Int) -> Void
    let onAcceptTag: (String) -> Void

    @AppStorage("sessionOutlineOpen") private var isOpen = false

    private var outline: SessionOutline { loaded.outline }

    /// Too many rows for the header area: the details scroll in a fixed
    /// height, so the summary or transcript below keeps its room.
    private var isLong: Bool {
        outline.actionItems.count + outline.decisions.count + (outline.topics.count + 2) / 3 > 8
    }

    /// One direction for the whole panel, from the outline's own text.
    private var direction: LayoutDirection {
        let sample = (outline.topics.map(\.title) + outline.actionItems.map(\.text)).joined(separator: " ")
        return TextDirection.paragraphDirection(sample)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !outline.topics.isEmpty || !outline.actionItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    if isOpen {
                        if isLong {
                            ScrollView { details.frame(maxWidth: .infinity, alignment: .leading) }
                                .frame(height: 220)
                        } else {
                            details
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .pageCard()
            }
            if !suggestedTags.isEmpty { suggestions }
        }
        .environment(\.layoutDirection, direction)
    }

    // MARK: - Header

    private var header: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isOpen.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .flipsForRightToLeftLayoutDirection(true)
                Text("Outline")
                    .font(.system(size: 13, weight: .semibold))
                Text(SessionOutlineText.counts(outline))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if loaded.isStale { staleBadge }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Outline, \(SessionOutlineText.counts(outline))")
        .accessibilityValue(isOpen ? "Open" : "Closed")
        .accessibilityHint(isOpen ? "Hides the topics and action items" : "Shows the topics and action items")
    }

    private var staleBadge: some View {
        Label("Older transcript", systemImage: "exclamationmark.triangle")
            .font(.system(size: 11))
            .foregroundStyle(.orange)
            .help("The transcript changed after this outline was made. Some times can be wrong.")
            .accessibilityLabel("Made from an older transcript")
    }

    // MARK: - Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !outline.topics.isEmpty {
                section("Topics") {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(Array(outline.topics.enumerated()), id: \.offset) { _, topic in
                            TopicChip(topic: topic) { onSeek(topic.startSeconds) }
                        }
                    }
                }
            }
            if !outline.actionItems.isEmpty {
                section("Action items") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(outline.actionItems.enumerated()), id: \.offset) { _, item in
                            OutlineItemRow(
                                systemImage: "circle",
                                text: item.text,
                                detail: SessionOutlineText.owner(item),
                                seconds: item.startSeconds,
                            ) { onSeek(item.startSeconds) }
                        }
                    }
                }
            }
            if !outline.decisions.isEmpty {
                section("Decisions") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(outline.decisions.enumerated()), id: \.offset) { _, decision in
                            OutlineItemRow(
                                systemImage: "checkmark.seal",
                                text: decision.text,
                                detail: nil,
                                seconds: decision.startSeconds,
                            ) { onSeek(decision.startSeconds) }
                        }
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    // MARK: - Suggestions

    private var suggestions: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            Text("Suggested tags")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            ForEach(suggestedTags, id: \.self) { tag in
                Button { onAcceptTag(tag) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .semibold))
                        DirectionalText(tag)
                            .font(.system(size: 11))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(style: .init(lineWidth: 1, dash: [3, 2])))
                    .foregroundStyle(Color.accentColor)
                    .contentShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Suggested by the AI. Click to add this tag.")
                .accessibilityLabel("Add suggested tag \(tag)")
            }
        }
    }
}

extension SessionOutlinePanel {
    /// The panel for a session page, or `nil` when the session has no outline.
    init?(detail: SessionDetail, onSeek: @escaping (Int) -> Void, onAcceptTag: @escaping (String) -> Void) {
        guard let loaded = detail.outline else { return nil }
        self.init(
            loaded: loaded,
            suggestedTags: Self.openSuggestions(loaded.outline, tags: detail.tags),
            onSeek: onSeek,
            onAcceptTag: onAcceptTag,
        )
    }

    /// The outline's suggestions that the user has not added or removed.
    static func openSuggestions(_ outline: SessionOutline, tags: SessionTags) -> [String] {
        outline.suggestedTags.filter { !tags.contains($0) && !tags.isRemoved($0) }
    }
}

// MARK: - Text

/// Strings of the outline panel, kept apart so tests can check them.
enum SessionOutlineText {
    /// "6 topics · 2 action items".
    static func counts(_ outline: SessionOutline) -> String {
        var parts: [String] = []
        if !outline.topics.isEmpty { parts.append(count(outline.topics.count, "topic", "topics")) }
        if !outline.actionItems.isEmpty {
            parts.append(count(outline.actionItems.count, "action item", "action items"))
        }
        if !outline.decisions.isEmpty { parts.append(count(outline.decisions.count, "decision", "decisions")) }
        return parts.joined(separator: " · ")
    }

    /// "Alex Kim · before Friday", or `nil` with neither.
    static func owner(_ item: SessionOutline.ActionItem) -> String? {
        let parts = [item.owner, item.due].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func time(_ seconds: Int) -> String {
        TranscriptParser.formatTimestamp(Double(seconds))
    }

    private static func count(_ value: Int, _ one: String, _ many: String) -> String {
        "\(value) \(value == 1 ? one : many)"
    }
}

// MARK: - Rows

/// A topic: its time and title. The summary shows as the help text.
private struct TopicChip: View {
    let topic: SessionOutline.Topic
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(SessionOutlineText.time(topic.startSeconds))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .environment(\.layoutDirection, .leftToRight)
                DirectionalText(topic.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(topic.summary ?? topic.title)
        .accessibilityLabel("\(topic.title), at \(SessionOutlineText.time(topic.startSeconds))")
        .accessibilityHint("Opens the transcript at this time")
    }
}

/// An action item or a decision: an icon, the text, the owner and due
/// date, and the time as a link.
private struct OutlineItemRow: View {
    let systemImage: String
    let text: String
    let detail: String?
    let seconds: Int
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                DirectionalText(text)
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    DirectionalText(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button(SessionOutlineText.time(seconds), action: action)
                .buttonStyle(.link)
                .font(.system(size: 11).monospacedDigit())
                .environment(\.layoutDirection, .leftToRight)
                .help("Open the transcript at this time")
                .accessibilityLabel("Go to \(SessionOutlineText.time(seconds))")
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Go to time", action)
    }
}
