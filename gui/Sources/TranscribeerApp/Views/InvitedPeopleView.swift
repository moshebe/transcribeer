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
    @State private var showsAll = false

    /// More people than this: the rest shows after "Show all".
    static let shownPeople = 12

    private var visiblePeople: [SessionPeople.Person] {
        showsAll ? model.people : Array(model.people.prefix(Self.shownPeople))
    }
    @FocusState private var addFocused: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Invited").font(.callout.weight(.semibold))
                Text("from the invitation; not proof of who joined")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 2, lineSpacing: 2) {
                ForEach(visiblePeople) { person in
                    PersonChip(person: person) {
                        renameText = person.name
                        renaming = person
                    } onRemove: {
                        model.removePerson(person)
                    } onEditAll: {
                        SettingsWindow.open(.people, with: openWindow)
                    }
                }
                if model.people.count > Self.shownPeople {
                    Button(showsAll ? "Show Fewer" : "Show all \(model.people.count)") { showsAll.toggle() }
                        .buttonStyle(.link)
                        .font(.callout)
                        .padding(.horizontal, 6)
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
            Text(renaming?.email == nil
                ? "The new name is used on this page and in the next summary."
                : "The new name is used in every meeting with this person, and in the next summaries.")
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
    let onEditAll: () -> Void

    var body: some View {
        Menu {
            Button("Rename…", action: onRename)
            Button("Remove", role: .destructive, action: onRemove)
            Divider()
            Button("Edit People…", action: onEditAll)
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
        .controlSize(.small)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(displayName): \(statusText)" + (person.email.map { "\n\($0)" } ?? ""))
    }

    private var displayName: String {
        if !person.name.isEmpty { return person.name }
        return person.email ?? "Unknown"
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
