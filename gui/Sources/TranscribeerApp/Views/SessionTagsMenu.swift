import SwiftUI

/// Right-click submenu with the tags of the clicked sessions. A checked tag
/// is on every one of them.
struct SessionTagsMenu: View {
    let allTags: [String]
    let tagLists: [[String]]
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void

    var body: some View {
        Menu("Tags") {
            ForEach(allTags, id: \.self) { tag in
                let coverage = TagCoverage.of(tag, in: tagLists)
                Toggle(
                    tag + (coverage == .some ? " (some)" : ""),
                    isOn: Binding(get: { coverage == .all }, set: { $0 ? onAdd(tag) : onRemove(tag) }),
                )
            }
        }
    }
}

/// Detail column when several sessions are selected: what Delete does, and
/// the tags of all selected sessions.
struct MultiSelectionPanel: View {
    let count: Int
    let allTags: [String]
    let tagLists: [[String]]
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void

    @State private var showRules = false

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("\(count) Meetings Selected")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Add or remove a tag for all of them. Press Delete to move them to the Trash.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            TagPicker(allTags: allTags, tagLists: tagLists, onAdd: onAdd, onRemove: onRemove) {
                showRules = true
            }
            .pageCard()
        }
        .padding(PageStyle.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showRules) { TagRulesSheet() }
    }
}
