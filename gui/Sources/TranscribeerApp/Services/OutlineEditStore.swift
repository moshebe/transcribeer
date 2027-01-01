import Foundation
import os.log
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "outline-edit")

/// Saves the user's changes of an outline at once, and registers Undo and
/// Redo for them. Every save goes to the folder it was made for, so a change
/// or an undo after the user opened another session still lands in the
/// right one.
@MainActor
struct OutlineEditStore {
    private final class Target {}
    private static let target = Target()

    let undoManager: UndoManager?
    /// Called after the outline of a folder changed on disk.
    let onChange: (URL) -> Void

    /// Apply `op` to the outline in `folder`. `base` is the `created_at` of
    /// the outline the user sees. Returns the error text, or `nil`.
    @discardableResult
    func apply(_ op: OutlineOp, in folder: URL, basedOn base: Date, at date: Date = Date()) -> String? {
        do {
            guard let change = try SessionManager.editOutline(in: folder, basedOn: base, { outline in
                op.apply(to: &outline, at: date)
            }) else { return nil }
            onChange(folder)
            register(put: change.before, back: change.after, in: folder, base: base, name: op.actionName)
            return nil
        } catch {
            logger.error("outline edit not saved: \(error.localizedDescription, privacy: .private)")
            return error.localizedDescription
        }
    }

    /// Undo writes `outline`; its Redo writes `other` again.
    private func register(
        put outline: SessionOutline,
        back other: SessionOutline,
        in folder: URL,
        base: Date,
        name: String,
    ) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: Self.target) { _ in
            MainActor.assumeIsolated {
                do {
                    try SessionManager.replaceOutline(with: outline, in: folder, basedOn: base)
                } catch {
                    // A new outline came meanwhile: the old one must not come back over it.
                    logger.error("outline undo skipped: \(error.localizedDescription, privacy: .private)")
                    return
                }
                onChange(folder)
                register(put: other, back: outline, in: folder, base: base, name: name)
            }
        }
        undoManager.setActionName(name)
    }
}
