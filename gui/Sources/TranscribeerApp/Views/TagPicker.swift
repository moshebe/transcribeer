import SwiftUI
import TranscribeerSessions

/// How many of the sessions being edited have a tag.
enum TagCoverage: Equatable {
    case none
    case some
    case all

    /// Coverage of `tag` over the tag lists of the sessions being edited.
    static func of(_ tag: String, in tagLists: [[String]]) -> Self {
        let count = tagLists.count { list in list.contains { SessionTags.same($0, tag) } }
        if count == 0 { return .none }
        return count == tagLists.count ? .all : .some
    }
}

/// Pick the tags of one or more sessions, and make a new tag. A click on a
/// tag all sessions have removes it from all; any other click adds it to all.
struct TagPicker: View {
    let allTags: [String]
    /// Tags of each session being edited.
    let tagLists: [[String]]
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void
    /// Opens the rules sheet. The host shows it: a sheet from a popover
    /// attaches to the wrong window.
    let onEditRules: () -> Void

    @State private var newTag = ""
    @FocusState private var newTagFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tagLists.count > 1 ? "Tags of \(tagLists.count) meetings" : "Tags")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(allTags, id: \.self) { tag in
                    let coverage = TagCoverage.of(tag, in: tagLists)
                    ToggleChip(
                        title: tag,
                        isOn: coverage == .all,
                        isMixed: coverage == .some,
                        accessibilityPrefix: "Tag",
                    ) {
                        if coverage == .all { onRemove(tag) } else { onAdd(tag) }
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("New tag", text: $newTag)
                    .textFieldStyle(.roundedBorder)
                    .focused($newTagFocused)
                    .onSubmit(addNewTag)
                    .accessibilityLabel("New tag name")
                Button("Add", action: addNewTag)
                    .disabled(SessionTags.clean(newTag) == nil)
            }
            HStack {
                Text("Rules add tags by title and people.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Edit Rules…", action: onEditRules)
                    .buttonStyle(.link)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func addNewTag() {
        guard let tag = SessionTags.clean(newTag) else { return }
        // An existing tag keeps its spelling.
        onAdd(allTags.first { SessionTags.same($0, tag) } ?? tag)
        newTag = ""
        newTagFocused = true
    }
}

/// The tags of the open session on its page, with a button that opens the
/// tag picker.
struct SessionTagsRow: View {
    let tags: SessionTags
    let allTags: [String]
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void

    @State private var showPicker = false
    @State private var showRules = false

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(tags.tags, id: \.self) { tag in
                TagChip(name: tag, isRule: tags.source(of: tag) == .rule)
                    .contextMenu {
                        Button("Remove Tag") { onRemove(tag) }
                    }
                    .accessibilityAction(named: "Remove") { onRemove(tag) }
            }
            Button(tags.isEmpty ? "Add Tag…" : "Edit Tags…") { showPicker.toggle() }
                .buttonStyle(.link)
                .font(.callout)
                .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                    TagPicker(allTags: allTags, tagLists: [tags.tags], onAdd: onAdd, onRemove: onRemove) {
                        showPicker = false
                        showRules = true
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .control])
                .help("Add or remove tags (⌃⌘T)")
        }
        .sheet(isPresented: $showRules) { TagRulesSheet() }
    }
}

/// Edit the word lists of the rule tags. A word in the title or the event
/// title adds the tag.
struct TagRulesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var texts: [String: String] = [:]
    @State private var tagOrder: [String] = []
    @State private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tag Rules")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("A tag is added when a word from its list is in the title or the calendar event title. "
                + "Separate words with commas. \"1:1\" is added when one other person was in the meeting.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(tagOrder, id: \.self) { tag in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tag).fontWeight(.semibold)
                            TextField("Words, separated by commas", text: binding(for: tag), axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(1...3)
                                .accessibilityLabel("Words for \(tag)")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            if saveFailed {
                Text("The rules could not be saved.")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Restore Defaults") { fill(TagRules()) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460, height: 420)
        .onAppear { fill(TagRulesStore.load()) }
    }

    private func binding(for tag: String) -> Binding<String> {
        Binding(get: { texts[tag, default: ""] }, set: { texts[tag] = $0 })
    }

    private func fill(_ rules: TagRules) {
        tagOrder = rules.wordTags
        texts = rules.words.mapValues { $0.joined(separator: ", ") }
    }

    private func save() {
        let words = Dictionary(uniqueKeysWithValues: tagOrder.map { tag in
            (tag, TagRulesStore.words(from: texts[tag, default: ""]))
        })
        if TagRulesStore.save(TagRules(words: words)) {
            dismiss()
        } else {
            saveFailed = true
        }
    }
}
