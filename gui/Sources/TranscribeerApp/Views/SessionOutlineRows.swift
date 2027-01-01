import SwiftUI
import TranscribeerSessions

/// The fields of an outline item in edit mode.
enum OutlineEditField: Hashable {
    case text
    case owner
    case due
}

/// What the user can do with one item. `toggleDone` is for action items.
struct OutlineItemActions {
    let edit: () -> Void
    let toggleDone: (() -> Void)?
    let delete: () -> Void
}

// MARK: - Topic

/// A topic: its time and title. A click opens the transcript at the time;
/// a double-click, Return, the pencil or the context menu edits the title.
/// The summary shows as the help text.
struct TopicChip: View {
    let topic: SessionOutline.Topic
    let actions: OutlineItemActions?
    let onSeek: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 5) {
            if let start = topic.startSeconds {
                Text(SessionOutlineText.time(start))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .environment(\.layoutDirection, .leftToRight)
            }
            DirectionalText(topic.title)
                .font(.system(size: 12))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            if let actions, hovering || focused {
                PencilButton(action: actions.edit)
                    .offset(x: 6, y: -6)
            }
        }
        .onTapGesture(perform: onSeek)
        .simultaneousGesture(TapGesture(count: 2).onEnded { actions?.edit() })
        .onHover { hovering = $0 }
        .focusable(actions != nil)
        .focused($focused)
        .onKeyPress(.return) { run(actions?.edit) }
        .onKeyPress(.space) { run(onSeek) }
        .onKeyPress(.delete) { run(actions?.delete) }
        .onKeyPress(.deleteForward) { run(actions?.delete) }
        .contextMenu { OutlineItemMenu(seconds: topic.startSeconds, done: false, actions: actions, onSeek: onSeek) }
        .help(topic.summary ?? topic.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SessionOutlineText.accessibilityLabel(
            text: topic.title,
            detail: nil,
            seconds: topic.startSeconds,
        ))
        .accessibilityAddTraits(topic.startSeconds == nil ? [] : .isButton)
        .accessibilityHint(topic.startSeconds == nil ? "" : "Opens the transcript at this time")
        .accessibilityAction { onSeek() }
        .outlineAccessibilityActions(actions)
    }
}

// MARK: - Action item or decision

/// An action item or a decision: a check box or an icon, the text, the owner
/// and due date, the pencil on hover and focus, and the time as a link.
struct OutlineItemRow: View {
    let kind: SessionOutline.ItemKind
    let text: String
    let detail: String?
    let seconds: Int?
    /// Always `false` for a decision, which has no check box.
    let done: Bool
    let actions: OutlineItemActions?
    let onSeek: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool

    private var isDone: Bool { hasCheckBox && done }
    private var hasCheckBox: Bool { kind == .actionItem }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            leadingIcon
            VStack(alignment: .leading, spacing: 1) {
                DirectionalText(text)
                    .font(.system(size: 12.5))
                    .strikethrough(isDone)
                    .foregroundStyle(isDone ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    DirectionalText(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .opacity(isDone ? 0.7 : 1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { actions?.edit() }
            Spacer(minLength: 8)
            if let actions {
                PencilButton(action: actions.edit)
                    .opacity(hovering || focused ? 1 : 0)
                    .accessibilityHidden(true)
            }
            if let seconds {
                Button(SessionOutlineText.time(seconds), action: onSeek)
                    .buttonStyle(.link)
                    .font(.system(size: 11).monospacedDigit())
                    .environment(\.layoutDirection, .leftToRight)
                    .help("Open the transcript at this time")
            }
        }
        .onHover { hovering = $0 }
        .focusable(actions != nil)
        .focused($focused)
        .onKeyPress(.return) { run(actions?.edit) }
        .onKeyPress(.space) { run(actions?.toggleDone) }
        .onKeyPress(.delete) { run(actions?.delete) }
        .onKeyPress(.deleteForward) { run(actions?.delete) }
        .contextMenu { OutlineItemMenu(seconds: seconds, done: done, actions: actions, onSeek: onSeek) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SessionOutlineText.accessibilityLabel(text: text, detail: detail, seconds: seconds))
        .accessibilityValue(hasCheckBox ? (done ? "Done" : "Not done") : "")
        .accessibilityAddTraits(hasCheckBox ? .isToggle : [])
        .accessibilityAction { if let toggle = actions?.toggleDone { toggle() } else { onSeek() } }
        .outlineAccessibilityActions(actions)
        .outlineTimeAction(seconds, onSeek)
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if hasCheckBox {
            Button { actions?.toggleDone?() } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(actions?.toggleDone == nil)
            .help(done ? "Mark as not done" : "Mark as done")
        } else {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 14)
        }
    }
}

// MARK: - Edit field

/// An item in edit mode: its text, and for an action item the owner and
/// due date. Return saves, Esc cancels, a click elsewhere saves. The text
/// direction follows what is typed.
struct OutlineItemField: View {
    let kind: SessionOutline.ItemKind
    @Bindable var state: OutlineEditState
    var field: FocusState<OutlineEditField?>.Binding
    let onCommit: () -> Void
    let onCancel: () -> Void

    @State private var hadFocus = false
    /// Set once when the field opens. A change while typing makes AppKit
    /// rebuild the field, and the field loses the keyboard focus.
    @State private var rightToLeft = false
    /// The panel's direction, from the outline text.
    @Environment(\.layoutDirection) private var panelDirection

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if kind != .topic {
                // Keeps the column of the check boxes and icons.
                Image(systemName: kind == .actionItem ? "circle" : "checkmark.seal")
                    .font(.system(size: kind == .actionItem ? 12 : 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            fields
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 4) {
            input($state.text, prompt: SessionOutlineText.sectionTitle(kind), label: "\(kind.title) text", .text)
            if kind == .actionItem {
                HStack(spacing: 6) {
                    input($state.owner, prompt: "Owner", label: "Owner", .owner)
                        .frame(maxWidth: 180)
                    input($state.due, prompt: "Due, like “by Friday”", label: "Due", .due)
                        .frame(maxWidth: 200)
                }
            }
        }
        .frame(minWidth: kind == .topic ? 220 : nil, maxWidth: kind == .topic ? 280 : .infinity, alignment: .leading)
        .onAppear {
            rightToLeft = state.text.isEmpty
                ? panelDirection == .rightToLeft
                : TextDirection.paragraphDirection(state.text) == .rightToLeft
            // The field takes the focus only after it is in the window.
            Task { @MainActor in field.wrappedValue = .text }
        }
        .onChange(of: field.wrappedValue) { _, new in
            if new != nil {
                hadFocus = true
            } else if hadFocus {
                // A click elsewhere saves.
                onCommit()
            }
        }
    }

    private func input(
        _ text: Binding<String>,
        prompt: String,
        label: String,
        _ which: OutlineEditField,
    ) -> some View {
        TextField(label, text: text, prompt: Text(prompt))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .font(.system(size: which == .text ? 12.5 : 11.5))
            .focused(field, equals: which)
            .onSubmit(onCommit)
            .onExitCommand(perform: onCancel)
            // The AppKit field aligns by left and right only: right for Hebrew.
            .multilineTextAlignment(rightToLeft ? .trailing : .leading)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel(label)
            .accessibilityHint("Return saves, Escape cancels")
    }
}

// MARK: - Parts

/// The pencil that edits an item, shown on hover and on keyboard focus.
private struct PencilButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "pencil")
                .font(.system(size: 10, weight: .medium))
                .padding(3)
                .background(.background, in: Circle())
                .overlay(Circle().strokeBorder(.separator))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Edit")
    }
}

/// The context menu of an item.
private struct OutlineItemMenu: View {
    let seconds: Int?
    let done: Bool
    let actions: OutlineItemActions?
    let onSeek: () -> Void

    var body: some View {
        if let actions {
            Button("Edit", action: actions.edit)
            if let toggle = actions.toggleDone {
                Button(done ? "Mark as Not Done" : "Mark as Done", action: toggle)
            }
        }
        if let seconds {
            Button("Go to \(SessionOutlineText.time(seconds))", action: onSeek)
        }
        if let actions {
            Divider()
            Button("Delete", role: .destructive, action: actions.delete)
        }
    }
}

extension View {
    /// VoiceOver actions "Edit" and "Delete" of an outline item.
    @ViewBuilder
    func outlineAccessibilityActions(_ actions: OutlineItemActions?) -> some View {
        if let actions {
            accessibilityAction(named: "Edit", actions.edit)
                .accessibilityAction(named: "Delete", actions.delete)
        } else {
            self
        }
    }
}

extension View {
    /// VoiceOver action "Go to time", for an item with a time.
    @ViewBuilder
    func outlineTimeAction(_ seconds: Int?, _ onSeek: @escaping () -> Void) -> some View {
        if seconds != nil {
            accessibilityAction(named: "Go to time", onSeek)
        } else {
            self
        }
    }
}

/// Run `action` for a key press; ignored when there is none.
private func run(_ action: (() -> Void)?) -> KeyPress.Result {
    guard let action else { return .ignored }
    action()
    return .handled
}
