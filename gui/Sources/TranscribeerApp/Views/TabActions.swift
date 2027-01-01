import SwiftUI

/// The forms of the action row next to the session tabs, widest first. The page
/// uses the first form that fits its width, so the row never makes the page
/// wider than the window and no label is cut.
enum TabActionsStyle: CaseIterable {
    /// Icons with their titles.
    case labels
    /// Icons only. Each action keeps its title for VoiceOver and its tooltip.
    case icons
    /// Icons only, and the less used actions (the transcript language and
    /// Restore Previous) move into the Re-transcribe menu.
    case compact
}

/// Title and icon, or the icon only (`TabActionsStyle`).
struct TabActionLabelStyle: LabelStyle {
    let iconOnly: Bool

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            IconOnlyLabelStyle().makeBody(configuration: configuration)
        } else {
            TitleAndIconLabelStyle().makeBody(configuration: configuration)
        }
    }
}
