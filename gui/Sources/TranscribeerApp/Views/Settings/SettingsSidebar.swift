import SwiftUI

/// The list of Settings pages. It takes the keyboard focus when the window
/// opens, so the up and down arrows move between pages at once.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPage
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { page in
                SettingsSidebarRow(page: page, isSelected: page == selection, isFocused: isFocused) {
                    selection = page
                    isFocused = true
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 44)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.04))
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand(perform: move)
        .onAppear { isFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
    }

    private func move(_ direction: MoveCommandDirection) {
        let pages = SettingsPage.allCases
        guard let index = pages.firstIndex(of: selection) else { return }
        switch direction {
        case .up where index > pages.startIndex:
            selection = pages[index - 1]
        case .down where index < pages.index(before: pages.endIndex):
            selection = pages[index + 1]
        default:
            break
        }
    }
}

// MARK: - Row

private struct SettingsSidebarRow: View {
    let page: SettingsPage
    let isSelected: Bool
    let isFocused: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(page.title)
            } icon: {
                Image(systemName: page.symbol)
                    .frame(width: 20)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected && isFocused ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .background(highlight, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(page.subtitle)
    }

    /// Accent color while the list has the focus, as in a macOS sidebar;
    /// gray when the focus is on the page.
    private var highlight: AnyShapeStyle {
        guard isSelected else { return AnyShapeStyle(.clear) }
        return isFocused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)
    }
}
