import SwiftUI
import TranscribeerCore

/// The outline panel of the session page and the jump from an outline time
/// to the transcript and the player.
extension SessionDetailView {
    /// "Making the outline…" while a job makes it, and the outline itself.
    /// Nothing when the session has no outline and none is being made.
    @ViewBuilder
    var outlinePanel: some View {
        if runner.isOutlining(session.path) {
            OutlineProgressRow()
        }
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

// MARK: - Outline progress

/// One quiet line while the outline is made. The summary above it is saved
/// and can be read, copied and edited meanwhile.
struct OutlineProgressRow: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Making the outline…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Making the outline. The summary is saved.")
    }
}
