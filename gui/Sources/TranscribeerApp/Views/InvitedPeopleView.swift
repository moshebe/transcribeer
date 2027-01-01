import SwiftUI
import TranscribeerSessions

/// The invited people of a session as chips. Each chip shows the guest's
/// answer; its menu renames or removes the person. The user can add people.
/// The edits are stored apart from the event, so a new match keeps them.
struct InvitedPeopleView: View {
    @Bindable var model: SessionCalendarModel

    @State private var newName = ""
    @State private var isAdding = false
    @State private var renaming: SessionPeople.Person?
    @State private var renameText = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Invited").font(.callout.weight(.semibold))
                Text("from the invitation; not proof of who joined")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 6) {
                ForEach(model.people) { person in
                    PersonChip(person: person) {
                        renameText = person.name
                        renaming = person
                    } onRemove: {
                        model.removePerson(person)
                    }
                }
                addControl
            }
        }
        .alert("Rename Person", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } },
        )) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let renaming { model.renamePerson(renaming, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("The new name is used on this page and in the next summary.")
        }
    }

    @ViewBuilder
    private var addControl: some View {
        if isAdding {
            TextField("Name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .focused($addFocused)
                .onSubmit(add)
                .onExitCommand { isAdding = false }
                .onAppear { addFocused = true }
        } else {
            Button {
                newName = ""
                isAdding = true
            } label: {
                Label("Add Person", systemImage: "plus")
            }
            .buttonStyle(.accessoryBar)
            .controlSize(.small)
        }
    }

    private func add() {
        model.addPerson(newName)
        newName = ""
        isAdding = false
    }
}

// MARK: - Chip

private struct PersonChip: View {
    let person: SessionPeople.Person
    let onRename: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Menu {
            Button("Rename…", action: onRename)
            Button("Remove", role: .destructive, action: onRemove)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon.name)
                    .foregroundStyle(icon.color)
                    .accessibilityLabel(statusText)
                Text(displayName)
                if person.isOrganizer {
                    Text("organizer").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
        .menuStyle(.button)
        .buttonStyle(.accessoryBar)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(displayName): \(statusText)")
    }

    private var displayName: String {
        if !person.name.isEmpty { return person.name }
        return person.email.flatMap { $0.split(separator: "@").first.map(String.init) } ?? "Unknown"
    }

    private var icon: (name: String, color: Color) {
        if person.isAdded { return ("person.crop.circle.badge.plus", .secondary) }
        return switch person.status {
        case "accepted": ("checkmark.circle.fill", .green)
        case "declined": ("xmark.circle.fill", .red)
        case "tentative": ("questionmark.circle.fill", .orange)
        default: ("circle.dashed", .secondary)
        }
    }

    private var statusText: String {
        if person.isAdded { return "added by you" }
        return switch person.status {
        case "accepted": "accepted"
        case "declined": "declined"
        case "tentative": "maybe"
        default: "no answer"
        }
    }
}

// MARK: - Layout

/// Lays out views in rows, starting a new row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size),
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let last = rows[rows.count - 1]
            let needed = last.indices.isEmpty ? size.width : last.width + spacing + size.width
            if needed > width, !last.indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
