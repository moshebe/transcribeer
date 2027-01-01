import SwiftUI

// MARK: - Shared glass background

extension ToolbarContent {
    /// On macOS 26 every toolbar item sits in a rounded glass frame sized to
    /// its content. A badge or a status text is not a button, so it gets no
    /// inner space and its edges touch the frame. This removes the frame when
    /// `hidden` is true. macOS 15 draws no frame, so nothing changes there.
    @ToolbarContentBuilder
    func sharedGlassHidden(_ hidden: Bool = true) -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(hidden ? .hidden : .automatic)
        } else {
            self
        }
    }
}
