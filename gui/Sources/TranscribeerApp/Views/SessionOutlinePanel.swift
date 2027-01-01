import SwiftUI
import TranscribeerSessions

/// What the outline panel can change, for a session page. Without it the
/// panel is read only.
struct OutlinePanelEditing {
    let state: OutlineEditState
    /// The session folder of the outline.
    let session: URL
    let apply: OutlineEditState.Apply
    /// "Make a New Outline…": `nil` while one is made or when there is no
    /// transcript.
    var makeNewOutline: (() -> Void)?
    /// "Restore Previous Outline": `nil` when no outline was replaced.
    var restorePrevious: (() -> Void)?
}

/// The outline of a session under its tags: a one-line header with the
/// counts, and, when open, the topics, action items and decisions.
/// A click on a time opens the transcript there and moves the player.
/// The check box of an action item marks it done with one click. A
/// double-click, the pencil or the context menu edits a text in place.
/// Suggested tags show as chips; a click adds one. An AI suggestion never
/// becomes a tag without that click.
struct SessionOutlinePanel: View {
    let loaded: SessionOutline.Loaded
    /// Suggestions that are not a tag of the session and not removed.
    let suggestedTags: [String]
    let onSeek: (Int) -> Void
    let onAcceptTag: (String) -> Void
    var editing: OutlinePanelEditing?

    @AppStorage("sessionOutlineOpen") private var isOpen = false
    @FocusState private var field: OutlineEditField?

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

    private var showsCard: Bool {
        !outline.topics.isEmpty || !outline.actionItems.isEmpty || outline.isEdited
            || editing?.state.isEditing == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsCard {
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
        HStack(spacing: 8) {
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
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Outline, \(SessionOutlineText.counts(outline))")
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityHint(isOpen ? "Hides the topics and action items" : "Shows the topics and action items")
            if outline.isEdited { editedBadge }
            if loaded.isStale { staleBadge }
            if loaded.isStale, let make = editing?.makeNewOutline {
                Button("Make a New Outline…", action: make)
                    .controlSize(.small)
                    .help("Make the outline again from the current transcript")
            }
            if let editing { OutlineMenu(outline: outline, editing: editing, isStale: loaded.isStale, add: add) }
        }
    }

    private var editedBadge: some View {
        Text("Edited")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .help("You changed this outline. A new summary keeps your changes.")
            .accessibilityLabel("Edited by you")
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
            if outline.isEmpty, editing?.state.isEditing != true { emptyDetails }
            if shows(.topic) {
                section(.topic) {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(Array(outline.topics.enumerated()), id: \.offset) { index, topic in
                            topicView(topic, at: index)
                        }
                        if isEditing(.new(.topic)) { newItemField(.topic) }
                    }
                }
            }
            if shows(.actionItem) {
                section(.actionItem) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(outline.actionItems.enumerated()), id: \.offset) { index, item in
                            actionItemView(item, at: index)
                        }
                        if isEditing(.new(.actionItem)) { newItemField(.actionItem) }
                    }
                }
            }
            if shows(.decision) {
                section(.decision) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(outline.decisions.enumerated()), id: \.offset) { index, decision in
                            decisionView(decision, at: index)
                        }
                        if isEditing(.new(.decision)) { newItemField(.decision) }
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }

    /// An outline the user emptied: a way to add again.
    private var emptyDetails: some View {
        HStack(spacing: 12) {
            Text("No items.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if editing != nil {
                ForEach([SessionOutline.ItemKind.actionItem, .decision, .topic], id: \.self) { kind in
                    Button("Add \(kind.title)") { add(kind) }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
            }
        }
    }

    private func shows(_ kind: SessionOutline.ItemKind) -> Bool {
        outline.count(kind) > 0 || isEditing(.new(kind))
    }

    private func section(_ kind: SessionOutline.ItemKind, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(SessionOutlineText.sectionTitle(kind))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
                if editing != nil, outline.canAdd(kind) {
                    Button { add(kind) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Add \(kind.name)")
                    .accessibilityLabel("Add \(kind.name)")
                }
            }
            content()
        }
    }

    // MARK: - Items

    @ViewBuilder
    private func topicView(_ topic: SessionOutline.Topic, at index: Int) -> some View {
        let id = SessionOutline.ItemID(.topic, index)
        if isEditing(.item(id)) {
            OutlineItemField(kind: .topic, state: stateForFields, field: $field, onCommit: commit, onCancel: cancel)
        } else {
            TopicChip(
                topic: topic,
                actions: actions(for: id),
                onSeek: { topic.startSeconds.map(onSeek) },
            )
        }
    }

    @ViewBuilder
    private func actionItemView(_ item: SessionOutline.ActionItem, at index: Int) -> some View {
        let id = SessionOutline.ItemID(.actionItem, index)
        if isEditing(.item(id)) {
            OutlineItemField(
                kind: .actionItem,
                state: stateForFields,
                field: $field,
                onCommit: commit,
                onCancel: cancel,
            )
        } else {
            OutlineItemRow(
                kind: .actionItem,
                text: item.text,
                detail: SessionOutlineText.owner(item),
                seconds: item.startSeconds,
                done: item.done,
                actions: actions(for: id),
                onSeek: { item.startSeconds.map(onSeek) },
            )
        }
    }

    @ViewBuilder
    private func decisionView(_ decision: SessionOutline.Decision, at index: Int) -> some View {
        let id = SessionOutline.ItemID(.decision, index)
        if isEditing(.item(id)) {
            OutlineItemField(kind: .decision, state: stateForFields, field: $field, onCommit: commit, onCancel: cancel)
        } else {
            OutlineItemRow(
                kind: .decision,
                text: decision.text,
                detail: nil,
                seconds: decision.startSeconds,
                done: false,
                actions: actions(for: id),
                onSeek: { decision.startSeconds.map(onSeek) },
            )
        }
    }

    private func newItemField(_ kind: SessionOutline.ItemKind) -> some View {
        OutlineItemField(kind: kind, state: stateForFields, field: $field, onCommit: commit, onCancel: cancel)
    }

    // MARK: - Editing

    /// The edit state for the fields. Only read while `editing` is set.
    private var stateForFields: OutlineEditState {
        editing?.state ?? OutlineEditState()
    }

    private func isEditing(_ target: OutlineEditState.Target) -> Bool {
        guard let editing else { return false }
        return editing.state.isEditing(target, in: editing.session)
    }

    /// The actions of one item, or `nil` when the panel is read only.
    private func actions(for item: SessionOutline.ItemID) -> OutlineItemActions? {
        guard let editing else { return nil }
        return OutlineItemActions(
            edit: { begin(.item(item)) },
            toggleDone: item.kind == .actionItem
                ? { run(.setDone(actionItem: item.index, done: !outline.actionItems[item.index].done)) }
                : nil,
            delete: {
                // An open field is saved first; a delete never shifts the item it edits.
                let editsThis = editing.state.isEditing(.item(item), in: editing.session)
                if editsThis { editing.state.cancel() } else { editing.state.commit() }
                run(.delete(item))
            },
        )
    }

    private func add(_ kind: SessionOutline.ItemKind) {
        isOpen = true
        begin(.new(kind))
    }

    private func begin(_ target: OutlineEditState.Target) {
        guard let editing else { return }
        let current: SessionOutline.ItemText? = if case let .item(item) = target { outline.text(of: item) } else { nil }
        editing.state.begin(
            target,
            current: current,
            session: editing.session,
            base: outline.createdAt,
            apply: editing.apply,
        )
        field = .text
    }

    private func run(_ op: OutlineOp) {
        guard let editing else { return }
        editing.apply(op, editing.session, outline.createdAt)
    }

    private func commit() {
        editing?.state.commit()
        field = nil
    }

    private func cancel() {
        editing?.state.cancel()
        field = nil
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
    init?(
        detail: SessionDetail,
        editing: OutlinePanelEditing?,
        onSeek: @escaping (Int) -> Void,
        onAcceptTag: @escaping (String) -> Void,
    ) {
        guard let loaded = detail.outline else { return nil }
        self.init(
            loaded: loaded,
            suggestedTags: Self.openSuggestions(loaded.outline, tags: detail.tags),
            onSeek: onSeek,
            onAcceptTag: onAcceptTag,
            editing: editing,
        )
    }

    /// The outline's suggestions that the user has not added or removed.
    static func openSuggestions(_ outline: SessionOutline, tags: SessionTags) -> [String] {
        outline.suggestedTags.filter { !tags.contains($0) && !tags.isRemoved($0) }
    }
}

// MARK: - Menu

/// The "…" menu of the header: add items, make a new outline, restore the
/// outline that the last new one replaced.
private struct OutlineMenu: View {
    let outline: SessionOutline
    let editing: OutlinePanelEditing
    let isStale: Bool
    let add: (SessionOutline.ItemKind) -> Void

    var body: some View {
        Menu {
            ForEach([SessionOutline.ItemKind.actionItem, .decision, .topic], id: \.self) { kind in
                Button("Add \(kind.title)") { add(kind) }
                    .disabled(!outline.canAdd(kind))
            }
            if editing.makeNewOutline != nil || editing.restorePrevious != nil {
                Divider()
            }
            if let make = editing.makeNewOutline, outline.isEdited || isStale {
                Button("Make a New Outline…", action: make)
            }
            if let restore = editing.restorePrevious {
                Button("Restore Previous Outline", action: restore)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add to the outline")
        .accessibilityLabel("Outline actions")
    }
}

// MARK: - Text

/// Strings of the outline panel, kept apart so tests can check them.
enum SessionOutlineText {
    /// "6 topics · 3 action items, 1 done · 1 decision"; "No items" for an
    /// outline the user emptied.
    static func counts(_ outline: SessionOutline) -> String {
        var parts: [String] = []
        if !outline.topics.isEmpty { parts.append(count(outline.topics.count, "topic", "topics")) }
        if !outline.actionItems.isEmpty {
            var items = count(outline.actionItems.count, "action item", "action items")
            if outline.doneCount > 0 { items += ", \(outline.doneCount) done" }
            parts.append(items)
        }
        if !outline.decisions.isEmpty { parts.append(count(outline.decisions.count, "decision", "decisions")) }
        return parts.isEmpty ? "No items" : parts.joined(separator: " · ")
    }

    static func sectionTitle(_ kind: SessionOutline.ItemKind) -> String {
        switch kind {
        case .topic: "Topics"
        case .actionItem: "Action items"
        case .decision: "Decisions"
        }
    }

    /// "Alex Kim · before Friday", or `nil` with neither.
    static func owner(_ item: SessionOutline.ActionItem) -> String? {
        let parts = [item.owner, item.due].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func time(_ seconds: Int) -> String {
        TranscriptParser.formatTimestamp(Double(seconds))
    }

    /// What VoiceOver reads for an item: text, owner and due, time.
    static func accessibilityLabel(text: String, detail: String?, seconds: Int?) -> String {
        var parts = [text]
        if let detail { parts.append(detail) }
        if let seconds { parts.append("at \(time(seconds))") }
        return parts.joined(separator: ", ")
    }

    private static func count(_ value: Int, _ one: String, _ many: String) -> String {
        "\(value) \(value == 1 ? one : many)"
    }
}
