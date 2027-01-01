import SwiftUI

/// One tag as a small rounded label. Hebrew text reads right to left.
struct TagChip: View {
    let name: String
    var isRule = false

    var body: some View {
        DirectionalText(name)
            .font(.system(size: 11))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            .help(isRule ? "Added by a rule. Remove it and no rule adds it again." : name)
            .accessibilityLabel("Tag \(name)")
    }
}

/// A button that is on or off, used for tags, people and status values.
/// On: the accent color, like the selected values in the mockups.
struct ToggleChip: View {
    let title: String
    let isOn: Bool
    /// Some of the selected sessions have the value, not all.
    var isMixed = false
    var accessibilityPrefix = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DirectionalText(title)
                .font(.system(size: 12))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(background, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if isMixed {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, style: .init(dash: [3, 2]))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityPrefix.isEmpty ? title : "\(accessibilityPrefix) \(title)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityValue(isOn ? "On" : isMixed ? "Some" : "Off")
    }

    private var background: AnyShapeStyle {
        if isOn { return AnyShapeStyle(Color.accentColor) }
        return AnyShapeStyle(Color.secondary.opacity(isMixed ? 0.25 : 0.12))
    }
}

/// Text laid out in its own direction: a Hebrew title reads right to left
/// and its punctuation stays in place, also inside an English layout.
struct DirectionalText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .environment(\.layoutDirection, TextDirection.paragraphDirection(text))
    }
}

/// Lays out views in rows, and starts a new row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = Self.size(of: subviews[index], maxWidth: bounds.width)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size),
                )
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// Natural size, but never wider than a row: a long tag truncates.
    private static func size(of subview: LayoutSubview, maxWidth: CGFloat) -> CGSize {
        subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
    }

    private func rows(for subviews: Subviews, width maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = Self.size(of: subviews[index], maxWidth: maxWidth)
            let added = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if added > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
