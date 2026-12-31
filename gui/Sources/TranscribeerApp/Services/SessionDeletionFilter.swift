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

    /// Toast text for sessions that were skipped, or nil when none were.
    static func skippedMessage(count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "1 session in use was not deleted."
        default: "\(count) sessions in use were not deleted."
        }
    }
}
