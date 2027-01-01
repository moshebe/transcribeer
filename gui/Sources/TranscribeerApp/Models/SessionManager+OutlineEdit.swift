import Foundation
import TranscribeerSessions

/// Errors from saving an edit of the outline.
enum OutlineEditError: LocalizedError, Equatable {
    case outlineMissing
    /// Another outline is on disk than the one the edit started from.
    case outlineReplaced

    var errorDescription: String? {
        switch self {
        case .outlineMissing: "The outline file is gone, so the change was not saved."
        case .outlineReplaced: "A new outline was saved while you edited, so the change was not saved."
        }
    }
}

// MARK: - Outline edited by the user

/// The user edits `outline.json` on the session page: done items, texts,
/// added and deleted items. Each change is written at once, with
/// `edited_at` in the file.
///
/// An edited outline is the user's. These rules keep it:
/// - A new summary, a summary edit and Restore Previous of the summary keep
///   it in place, also when the transcript changed (`keptOutlineText`).
/// - The outline step after a summary makes no outline for it, and
///   "Make Outlines…" in Settings skips it (`saveOutline`, `OutlineBackfill`).
/// - Only "Make a New Outline…" on the page replaces it, after the user
///   confirms. The edited outline then goes to `previous/outline-replaced.json`,
///   and "Restore Previous Outline" swaps the two.
extension SessionManager {
    /// The file in `previous/` that holds the edited outline that the last
    /// "Make a New Outline…" replaced.
    static let replacedOutlineFile = "outline-replaced.json"

    /// A change of the outline, for undo: the outline before and after.
    struct OutlineChange: Equatable {
        let before: SessionOutline
        let after: SessionOutline
    }

    /// The outline of `dir` has `edited_at`.
    static func hasEditedOutline(_ dir: URL) -> Bool {
        SessionOutline.load(folder: dir)?.outline.isEdited ?? false
    }

    /// The outline that stays when a new summary replaces the summary: one
    /// that matches `transcript.txt`, or one the user edited. As file text.
    static func keptOutlineText(_ dir: URL) -> String? {
        guard let loaded = SessionOutline.load(folder: dir), loaded.status == .fresh || loaded.outline.isEdited
        else { return nil }
        return try? String(contentsOf: dir.appendingPathComponent(SessionOutline.fileName), encoding: .utf8)
    }

    /// Apply `change` to the outline on disk and write it. `base` is the
    /// `created_at` of the outline the user sees; when the outline on disk
    /// is another one, nothing is written (`OutlineEditError.outlineReplaced`).
    /// `nil` when `change` changed nothing.
    @discardableResult
    static func editOutline(
        in dir: URL,
        basedOn base: Date,
        fileOps: SessionFileOps = .live,
        _ change: (inout SessionOutline) -> Bool,
    ) throws -> OutlineChange? {
        let before = try outlineOnDisk(dir, basedOn: base)
        var after = before
        guard change(&after), after != before else { return nil }
        try writeOutline(after, in: dir, fileOps: fileOps)
        return OutlineChange(before: before, after: after)
    }

    /// Write `outline` in place of the outline on disk, for Undo and Redo.
    /// Same check of `base` as `editOutline`.
    static func replaceOutline(
        with outline: SessionOutline,
        in dir: URL,
        basedOn base: Date,
        fileOps: SessionFileOps = .live,
    ) throws {
        let current = try outlineOnDisk(dir, basedOn: base)
        guard current != outline else { return }
        try writeOutline(outline, in: dir, fileOps: fileOps)
    }

    /// Give the action items owned by `old` the owner `new` after a speaker
    /// rename. Best effort: an outline that can't be written keeps its owners.
    @discardableResult
    static func renameOutlineOwner(_ old: String, to new: String, in dir: URL) -> Bool {
        guard let loaded = SessionOutline.load(folder: dir) else { return false }
        var outline = loaded.outline
        guard outline.renameOwner(old, to: new) else { return false }
        return (try? writeOutline(outline, in: dir, fileOps: .live)) != nil
    }

    // MARK: Replaced outline

    static func hasReplacedOutline(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: replacedOutlineURL(dir).path)
    }

    /// Swap the outline with the one in `previous/outline-replaced.json`, so
    /// a second restore undoes the first.
    static func restoreReplacedOutline(in dir: URL, fileOps: SessionFileOps = .live) throws {
        let replaced = replacedOutlineURL(dir)
        guard FileManager.default.fileExists(atPath: replaced.path) else {
            throw SessionResultError.noPreviousVersion
        }
        let current = dir.appendingPathComponent(SessionOutline.fileName)
        try SessionFileTransaction.run(in: dir, ops: fileOps) { txn in
            try txn.moveIfPresent(current, to: txn.work.appendingPathComponent("current"))
            try txn.move(replaced, to: current)
            try txn.moveIfPresent(txn.work.appendingPathComponent("current"), to: replaced)
        }
        SessionIndexWriter.shared.sessionChanged(dir)
    }

    static func replacedOutlineURL(_ dir: URL) -> URL {
        previousDir(dir).appendingPathComponent(replacedOutlineFile)
    }

    // MARK: Helpers

    private static func outlineOnDisk(_ dir: URL, basedOn base: Date) throws -> SessionOutline {
        guard let loaded = SessionOutline.load(folder: dir) else { throw OutlineEditError.outlineMissing }
        guard loaded.outline.createdAt == base else { throw OutlineEditError.outlineReplaced }
        return loaded.outline
    }

    private static func writeOutline(_ outline: SessionOutline, in dir: URL, fileOps: SessionFileOps) throws {
        try fileOps.write(outline.jsonData(), dir.appendingPathComponent(SessionOutline.fileName))
        SessionIndexWriter.shared.sessionChanged(dir)
    }
}
