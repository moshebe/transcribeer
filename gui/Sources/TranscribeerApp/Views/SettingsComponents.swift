import SwiftUI

/// Small coloured pill used by every Settings status row. Module-internal so
/// the transcription tab and the summarization tab can both render badges
/// without duplicating styling.
struct SettingsBadgeStyle: ViewModifier {
    let tint: Color
    var font: Font = .caption2

    func body(content: Content) -> some View {
        content
            .font(font)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.18), in: Capsule())
            .foregroundStyle(tint)
    }
}

/// Orange "DEV" lozenge shown in Settings and the History toolbar when running
/// a dev build (`make dev` / bundle ID ending in `.dev`).
struct DevBadge: View {
    var body: some View {
        Text("DEV")
            .modifier(SettingsBadgeStyle(tint: .orange, font: .caption.weight(.semibold)))
            .help("Running a local dev build")
    }
}

/// Status icon used by every Summarization / Transcription status row.
/// Centralising the icon/colour mapping keeps status views visually
/// consistent and ensures every icon carries an explicit accessibility label.
struct SettingsStatusIcon: View {
    enum Kind { case loading, ok, warning, error }

    let kind: Kind
    let accessibilityLabel: String

    var body: some View {
        Group {
            switch kind {
            case .loading:
                ProgressView().controlSize(.mini)
            case .ok:
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            case .warning:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .error:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Page layout

/// Shared measures of the Settings pages, so every page has the same width
/// and spacing.
enum SettingsLayout {
    /// Widest a settings card gets; wider windows get side margins.
    static let columnWidth: CGFloat = 700
    /// Inner margin of a grouped `Form`, so a page title lines up with the cards.
    static let formInset: CGFloat = 20

    static func sideMargin(for width: CGFloat) -> CGFloat {
        max(0, (width - columnWidth) / 2)
    }
}

extension View {
    /// Style of a Settings page form: grouped boxes in a centered column.
    func settingsForm() -> some View {
        modifier(SettingsFormModifier())
    }
}

private struct SettingsFormModifier: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .formStyle(.grouped)
                .contentMargins(.horizontal, SettingsLayout.sideMargin(for: proxy.size.width), for: .scrollContent)
        }
    }
}

/// A rarely needed group of options, closed until the user opens it.
struct AdvancedSettingsSection<Content: View>: View {
    var title = "Advanced"
    @ViewBuilder let content: Content
    @State private var isExpanded = false

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                content
            } label: {
                Text(title)
            }
        }
    }
}

/// Label of a stepper row: a title, an optional line of help, and the value
/// at the trailing edge, next to the stepper.
struct SettingsValueLabel: View {
    let title: String
    var detail: String?
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
