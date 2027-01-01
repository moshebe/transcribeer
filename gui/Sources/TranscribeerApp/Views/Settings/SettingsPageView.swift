import SwiftUI

/// One Settings page: its title and one line about it, then its content.
/// Form pages get side margins in a wide window, and the title lines up
/// with their boxes.
struct SettingsPageView<Content: View>: View {
    let page: SettingsPage
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { proxy in
                header
                    .padding(.horizontal, headerInset(for: proxy.size.width))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 76)
            content
                .id(page)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(page.title)
                .font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(page.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 24)
    }

    private func headerInset(for width: CGFloat) -> CGFloat {
        page == .prompts ? 16 : SettingsLayout.sideMargin(for: width) + SettingsLayout.formInset
    }
}
