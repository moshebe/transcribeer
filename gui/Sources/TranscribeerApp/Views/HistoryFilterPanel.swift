import SwiftUI

/// Top of the History sidebar: the Filter button and, when open, the tags,
/// people and status values to filter by. Works together with the search
/// field: a row must match both.
struct HistoryFilterPanel: View {
    @Binding var filter: HistoryFilter
    @Binding var isExpanded: Bool
    let tagOptions: [String]
    let peopleOptions: [String]
    /// People not in `peopleOptions`, offered in a menu.
    let morePeople: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if filter.isActive, !isExpanded {
                Text(filter.summary(tagNames: tagOptions, peopleNames: peopleOptions))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityLabel("Filtered by \(filter.summary(tagNames: tagOptions, peopleNames: peopleOptions))")
            }
            if isExpanded { facets }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                Label(
                    filter.isActive ? "Filter (\(filter.count))" : "Filter",
                    systemImage: filter.isActive
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease.circle",
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(filter.isActive ? .accentColor : nil)
            .help(isExpanded ? "Hide the filter" : "Filter by tag, person or status")
            .accessibilityValue(isExpanded ? "Open" : "Closed")
            .keyboardShortcut("f", modifiers: [.command, .option])
            Spacer(minLength: 0)
            if filter.isActive {
                Button("Clear") { filter.clear() }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    .help("Show all meetings")
                    .accessibilityLabel("Clear filter")
            }
        }
    }

    private var facets: some View {
        VStack(alignment: .leading, spacing: 8) {
            facet("Tags") {
                ForEach(tagOptions, id: \.self) { tag in
                    ToggleChip(title: tag, isOn: filter.hasTag(tag), accessibilityPrefix: "Tag") {
                        filter.toggleTag(tag)
                    }
                }
            }
            if !peopleOptions.isEmpty {
                facet("People") {
                    ForEach(peopleOptions, id: \.self) { name in
                        ToggleChip(title: name, isOn: filter.hasPerson(name), accessibilityPrefix: "Person") {
                            filter.togglePerson(name)
                        }
                    }
                    if !morePeople.isEmpty { morePeopleMenu }
                }
            }
            facet("Status") {
                ForEach(SessionStatus.allCases) { status in
                    ToggleChip(title: status.rawValue, isOn: filter.hasStatus(status), accessibilityPrefix: "Status") {
                        filter.toggleStatus(status)
                    }
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: PageStyle.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: PageStyle.cardRadius).strokeBorder(.separator))
        .transition(.opacity)
    }

    private var morePeopleMenu: some View {
        Menu("More…") {
            ForEach(morePeople, id: \.self) { name in
                Button(name) { filter.togglePerson(name) }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.system(size: 12))
        .accessibilityLabel("More people")
    }

    private func facet(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 4, lineSpacing: 4) { content() }
        }
    }
}

/// What the sidebar shows when the search and the filter list no meeting: a
/// row of the list, so it never covers the Queue row.
struct HistoryNoMatchView: View {
    let query: String
    let filterIsActive: Bool
    let onClearFilter: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No meeting matches")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if filterIsActive {
                Button("Clear Filter", action: onClearFilter)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, PageStyle.gutter)
        .frame(maxWidth: .infinity)
    }

    private var detail: String {
        let hasQuery = HistorySearchFolding.normalizedQuery(query) != nil
        switch (hasQuery, filterIsActive) {
        case (true, true): return "Nothing fits \"\(query)\" and the filter."
        case (true, false): return "Nothing fits \"\(query)\"."
        default: return "No meeting has all the picked values."
        }
    }
}
