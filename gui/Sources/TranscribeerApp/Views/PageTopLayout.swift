import SwiftUI

/// A page as two subviews: a top part (header, panels) and the content under it.
///
/// The top part gets its natural height, but never so much that less than
/// `contentMinHeight` is left for the content. Put the top part in a
/// `ScrollView`: when it is taller than its space, it scrolls.
///
/// With a height offered, the page takes exactly that height. So a tall top
/// part never makes the page's minimum height larger than the window: the split
/// view would then grow past the window and move the sidebar and the page up.
struct PageTopLayout: Layout {
    /// The height kept for the content (tab content, player bar).
    var contentMinHeight: CGFloat = 200

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        let width = proposal.width ?? ideal.map(\.width).max() ?? 0
        return CGSize(width: width, height: proposal.height ?? ideal.map(\.height).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let top = subviews.first else { return }
        let natural = top.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let topHeight = min(natural, max(0, bounds.height - contentMinHeight))
        top.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: topHeight))
        guard subviews.count > 1 else { return }
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + topHeight),
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height - topHeight),
        )
    }
}
