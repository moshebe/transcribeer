import SwiftUI
import TranscribeerCore
import TranscribeerSessions

/// The outline panel of the session page, its edits, and the jump from an
/// outline time to the transcript and the player.
extension SessionDetailView {
    /// "Making the outline…" while a job makes it, and the outline itself.
    /// Nothing when the session has no outline and none is being made.
    @ViewBuilder
    var outlinePanel: some View {
        if runner.isOutlining(session.path) {
            OutlineProgressRow()
        }
        SessionOutlinePanel(detail: detail, editing: outlineEditing, onSeek: jump(to:)) { tagsRow?.onAdd($0) }
    }

    /// The edits of the outline. Every change is saved to the folder it was
    /// made in, with Undo.
    private var outlineEditing: OutlinePanelEditing {
        let folder = session.path
        let store = OutlineEditStore(undoManager: undoManager, onChange: onOutlineChanged)
        let makesOutline = runner.isOutlining(folder) || runner.hasOutlineJob(folder)
        return OutlinePanelEditing(
            state: outlineEdit,
            session: folder,
            apply: { op, folder, base in
                if let error = store.apply(op, in: folder, basedOn: base) { statusText = error }
            },
            makeNewOutline: detail.transcript.isEmpty || makesOutline ? nil : { askForNewOutline() },
            restorePrevious: SessionManager.hasReplacedOutline(folder) && !makesOutline
                ? { restoreReplacedOutline(folder) }
                : nil,
        )
    }

    /// Save an open outline field to its own session folder.
    func finishOutlineEdit() {
        outlineEdit.commit()
    }

    /// "Make a New Outline…": asks first when it replaces the user's edits.
    private func askForNewOutline() {
        finishOutlineEdit()
        if detail.outline?.outline.isEdited == true {
            confirmNewOutline = true
        } else {
            makeNewOutline(replacesEdit: false)
        }
    }

    func makeNewOutline(replacesEdit: Bool) {
        if runner.enqueueNewOutline(session.path, config: config, replacesEdit: replacesEdit) {
            statusText = "A new outline is in the queue."
        }
    }

    private func restoreReplacedOutline(_ folder: URL) {
        finishOutlineEdit()
        do {
            try SessionManager.restoreReplacedOutline(in: folder)
            onOutlineChanged(folder)
            statusText = "Previous outline restored. Restore it again to go back."
        } catch {
            statusText = error.localizedDescription
        }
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

// MARK: - New outline over an edited one

/// "Make a New Outline…" on an outline that the user edited. The new one
/// does not replace the edit silently: the app asks first, and says that
/// Restore Previous Outline brings the edited one back.
enum EditedOutlinePolicy {
    static let title = "Replace your edited outline?"
    static let confirmTitle = "Make a New Outline"

    static func message(hasPrevious: Bool) -> String {
        let keep = "You changed this outline. The new outline takes its place, and your outline becomes the "
            + "previous version. To get it back, choose Restore Previous Outline."
        return hasPrevious ? keep + " The outline that Restore Previous Outline keeps now is removed." : keep
    }
}

extension View {
    /// Asks before a new outline replaces an edited one.
    func editedOutlineConfirmation(
        _ isPresented: Binding<Bool>,
        session: URL,
        onConfirm: @escaping () -> Void,
    ) -> some View {
        confirmationDialog(EditedOutlinePolicy.title, isPresented: isPresented, titleVisibility: .visible) {
            Button(EditedOutlinePolicy.confirmTitle, action: onConfirm)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(EditedOutlinePolicy.message(hasPrevious: SessionManager.hasReplacedOutline(session)))
        }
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
