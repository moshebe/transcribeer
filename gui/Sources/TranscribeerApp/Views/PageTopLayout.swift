import SwiftUI

/// A page as two subviews: a top part (header, cards) and the lower part under it
/// (tab bar, tab content, player).
///
/// The lower part always gets its own minimum height and `contentReserve`
/// more for its flexible content. The top part gets its natural height, but
/// not more than what is left; put it in a `PageTopScroll`, so it scrolls when
/// it is taller than its space.
///
/// With a height offered, the page takes exactly that height. So a tall top
/// part never makes the page's minimum height larger than the window: the split
/// view would then grow past the window and move the sidebar and the page up.
struct PageTopLayout: Layout {
    /// Room kept for the tab content (the summary or transcript text) above
    /// the lower part's own minimum, when the window has it.
    var contentReserve: CGFloat = 100

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        let width = proposal.width ?? ideal.map(\.width).max() ?? 0
        return CGSize(width: width, height: proposal.height ?? ideal.map(\.height).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let top = subviews.first else { return }
        let natural = top.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let lowerMin = subviews.count > 1
            ? subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: 0)).height
            : 0
        let topHeight = min(natural, max(0, bounds.height - lowerMin - contentReserve))
        top.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: topHeight))
        guard subviews.count > 1 else { return }
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + topHeight),
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height - topHeight),
        )
    }
}

/// The scrolling top part of a page. When more of it is below the visible
/// part, a soft fade and a line show the cut.
struct PageTopScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var hasMoreBelow = false

    var body: some View {
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height > 1
        } action: { _, more in
            hasMoreBelow = more
        }
        .overlay(alignment: .bottom) {
            if hasMoreBelow {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color(nsColor: .textBackgroundColor).opacity(0), Color(nsColor: .textBackgroundColor)],
                        startPoint: .top,
                        endPoint: .bottom,
                    )
                    .frame(height: 28)
                    Divider()
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        // The fade never draws above a short or empty top part.
        .clipped()
    }
}

/// Where the session page's tab bar is, in global coordinates. The window
/// height test reads it to check that the tab bar never scrolls away.
struct SessionTabBarFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}
