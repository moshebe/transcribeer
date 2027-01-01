import SwiftUI
import TranscribeerSessions

/// Popover to name one speaker label in the whole transcript: type a name,
/// or pick one of the people of the session. The label in `transcript.txt`
/// stays; the name is saved in `meta.json`.
struct SpeakerRenamePopover: View {
    /// The label in the transcript ("Speaker 0", "Them").
    let label: String
    /// The name it has now, or `nil`.
    let currentName: String?
    /// People of the session to pick from.
    let people: [String]
    /// Called with the new name; `nil` puts the label back.
    let onSave: (String?) -> Void
    let onCancel: () -> Void

    @State private var name = ""
    /// Return can reach both the field and the default button: save once.
    @State private var isSaved = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Name “\(label)” in the whole transcript")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Name", text: $name, prompt: Text(label))
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit(save)
                .accessibilityLabel("Name for \(label)")

            if !choices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("People in this meeting")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    FlowChips(names: choices) { person in
                        name = person
                        save()
                    }
                }
            }

            HStack(spacing: 8) {
                if currentName != nil {
                    Button("Use “\(label)”") { finish(nil) }
                        .help("Remove the name and show the label again")
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(SpeakerNames.clean(name) == currentName)
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            name = currentName ?? ""
            fieldFocused = true
        }
    }

    /// People not yet the name of this label.
    private var choices: [String] {
        people.filter { $0 != currentName }
    }

    private func save() {
        finish(SpeakerNames.clean(name))
    }

    private func finish(_ newName: String?) {
        guard !isSaved else { return }
        isSaved = true
        onSave(newName)
    }
}

// MARK: - Chips

/// People as small buttons that wrap onto more lines.
private struct FlowChips: View {
    let names: [String]
    let onPick: (String) -> Void

    var body: some View {
        WrappingLayout(spacing: 6) {
            ForEach(names, id: \.self) { person in
                Button(person) { onPick(person) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Use this name")
            }
        }
    }
}

/// Lays out its views in rows, left to right (right to left in RTL).
private struct WrappingLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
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
            if !last.indices.isEmpty, last.width + spacing + size.width > width {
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
