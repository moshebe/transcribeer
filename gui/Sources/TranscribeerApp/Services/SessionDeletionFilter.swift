import Foundation

/// Splits a delete request into the sessions that can go to the Trash and the
/// ones the pipeline still uses (recording, queued or processing).
enum SessionDeletionFilter {
    /// Help text on a disabled Delete item.
    static let inUseHelp = "Stop or cancel processing first"

    static func split<T>(_ targets: [T], isInUse: (T) -> Bool) -> (deletable: [T], inUse: [T]) {
        var deletable: [T] = []
        var inUse: [T] = []
        for target in targets {
            if isInUse(target) {
                inUse.append(target)
            } else {
                deletable.append(target)
            }
        }
        return (deletable, inUse)
    }

    /// Toast text after a delete: how many sessions moved to the Trash and
    /// which ones failed. Empty when nothing was tried.
    static func deletedMessage(deleted: Int, failed: [String]) -> String {
        switch (deleted, failed.count) {
        case (0, 0): ""
        case (1, 0): "Session moved to Trash."
        case (_, 0): "\(deleted) sessions moved to Trash."
        case (0, _): "Failed to delete: \(failed.joined(separator: ", "))"
        default: "\(deleted) deleted; failed: \(failed.joined(separator: ", "))"
        }
    }

    /// Title of the delete confirmation, the same in the sidebar and the detail view.
    static func confirmTitle(names: [String]) -> String {
        switch names.count {
        case 0: "Delete session?"
        case 1: "Delete \"\(names[0])\"?"
        default: "Delete \(names.count) sessions?"
        }
    }

    /// Message of the delete confirmation, the same in the sidebar and the detail view.
    static func confirmMessage(count: Int) -> String {
        count > 1
            ? "The \(count) session folders, with their recordings, transcripts and summaries, "
                + "will be moved to the Trash."
            : "The session folder, with its recording, transcript and summary, will be moved to the Trash."
    }

    /// Toast text for sessions that were skipped, or nil when none were.
    static func skippedMessage(count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "1 session in use was not deleted."
        default: "\(count) sessions in use were not deleted."
        }
    }
}
