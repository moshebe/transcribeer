import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "session-trash")

/// A session folder the app moved to the Trash, with where it came from,
/// so Undo can put it back.
struct TrashedSession: Equatable {
    let original: URL
    let trashed: URL
    let name: String
}

/// Moves session folders to the Trash and back.
enum SessionTrash {
    /// Move `dir` to the Trash. Returns where it is now, or `nil` when the
    /// move failed.
    static func moveToTrash(_ dir: URL, name: String) -> TrashedSession? {
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: dir, resultingItemURL: &resulting)
        } catch {
            logger.error("move to Trash failed: \(error.localizedDescription, privacy: .private)")
            return nil
        }
        SessionIndexWriter.shared.sessionRemoved(dir)
        guard let trashed = resulting as URL? else { return nil }
        return TrashedSession(original: dir, trashed: trashed, name: name)
    }

    /// Put `items` back where they were. A folder is not put back when its
    /// old place is taken again (a folder with the same name) or it left the
    /// Trash. Returns the names that could not be put back.
    static func restore(_ items: [TrashedSession]) -> [String] {
        var failed: [String] = []
        for item in items {
            let fileManager = FileManager.default
            guard !fileManager.fileExists(atPath: item.original.path),
                  fileManager.fileExists(atPath: item.trashed.path)
            else {
                failed.append(item.name)
                continue
            }
            do {
                try fileManager.moveItem(at: item.trashed, to: item.original)
                SessionIndexWriter.shared.sessionChanged(item.original)
            } catch {
                logger.error("restore from Trash failed: \(error.localizedDescription, privacy: .private)")
                failed.append(item.name)
            }
        }
        return failed
    }

    /// Toast text for sessions just moved to the Trash.
    static func movedMessage(_ items: [TrashedSession]) -> String {
        if items.count == 1, let item = items.first { return "\u{201C}\(item.name)\u{201D} moved to Trash" }
        return "\(items.count) meetings moved to Trash"
    }

    /// Toast text after Undo.
    static func restoredMessage(restored: Int, failed: [String]) -> String {
        guard !failed.isEmpty else {
            return restored == 1 ? "Meeting restored." : "\(restored) meetings restored."
        }
        return "Restore failed for \(failed.joined(separator: ", ")). Look in the Trash."
    }
}

// MARK: - Undo

/// The last delete of the History list, for the Undo toast and Edit > Undo.
@MainActor
@Observable
final class SessionTrashUndo {
    /// Sessions the last delete moved to the Trash. Empty hides the toast.
    private(set) var lastTrashed: [TrashedSession] = []
    /// Undo target of the last delete only, so the toast's Undo removes that
    /// Edit > Undo entry and leaves older ones.
    @ObservationIgnored private var lastTarget = UndoTarget()

    private final class UndoTarget {}

    /// Show the toast for `trashed` and register Edit > Undo, which calls
    /// `onRestore` with the same sessions.
    func offer(
        _ trashed: [TrashedSession],
        undoManager: UndoManager?,
        onRestore: @escaping @MainActor ([TrashedSession]) -> Void,
    ) {
        guard !trashed.isEmpty else { return }
        lastTrashed = trashed
        lastTarget = UndoTarget()
        undoManager?.registerUndo(withTarget: lastTarget) { _ in
            MainActor.assumeIsolated { onRestore(trashed) }
        }
        undoManager?.setActionName("Move to Trash")
    }

    /// The toast's Undo button: the sessions to put back. Edit > Undo for
    /// them goes away, so they are not put back twice.
    func takeForUndo(undoManager: UndoManager?) -> [TrashedSession] {
        let items = lastTrashed
        undoManager?.removeAllActions(withTarget: lastTarget)
        lastTrashed = []
        return items
    }

    func dismiss() {
        lastTrashed = []
    }

    /// Put `items` back. Returns the toast text.
    func restore(_ items: [TrashedSession]) -> String {
        let failed = SessionTrash.restore(items)
        if items.contains(where: lastTrashed.contains) { lastTrashed = [] }
        return SessionTrash.restoredMessage(restored: items.count - failed.count, failed: failed)
    }
}
