import SwiftUI

/// Shared measures for reading pages. Colors stay the system ones, so dark
/// mode, the accent color and Increase Contrast work without extra code.
enum PageStyle {
    /// Longest comfortable line of text.
    static let columnWidth: CGFloat = 720
    static let gutter: CGFloat = 24
    static let textSize: CGFloat = 14
    static let lineSpacing: CGFloat = 4
    static let cardRadius: CGFloat = 10
}

extension View {
    /// Center the content in the reading column, with a gutter on both sides.
    func pageColumn() -> some View {
        frame(maxWidth: PageStyle.columnWidth, alignment: .leading)
            .padding(.horizontal, PageStyle.gutter)
            .frame(maxWidth: .infinity)
    }

    /// A bordered box for options inside a page.
    func pageCard() -> some View {
        background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: PageStyle.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PageStyle.cardRadius).strokeBorder(.separator))
    }
}
