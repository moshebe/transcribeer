import SwiftUI
import TranscribeerCore

/// The outline panel of the session page and the jump from an outline time
/// to the transcript and the player.
extension SessionDetailView {
    /// Nothing when the session has no outline.
    var outlinePanel: SessionOutlinePanel? {
        SessionOutlinePanel(detail: detail, onSeek: jump(to:)) { tagsRow?.onAdd($0) }
    }

    /// Open the transcript at the line of `seconds` and move the player
    /// there (the player ignores a seek with no audio).
    func jump(to seconds: Int) {
        activeTab = .transcript
        let lines = TranscriptFormatter.parse(detail.transcript)
        playerVM.seek(to: Double(seconds))
        transcriptJump = TranscriptJump(seconds: seconds, in: lines, after: transcriptJump) ?? transcriptJump
    }
}
