import Foundation
import TranscribeerSessions

// MARK: - Outline after the summary

/// The outline and the sidebar description come after the summary is saved,
/// so they are written in a second step. They must never land next to a
/// summary or a transcript they do not belong to.
extension SessionManager {
    /// `meta.json` key of the outline call's usage, next to `summarization_meta`.
    /// Same fields as `summarization_meta` (`PipelineUsage.dict()`). A
    /// summarization stage key: it moves to `previous/` with the outline.
    static let outlineUsageKey = "outline_meta"

    /// What `saveOutline` wrote.
    struct OutlineSave: Equatable {
        var outline = false
        var description = false
    }

    /// Write `outline.json` with `outline_meta`, and `description.txt`, in one
    /// step.
    ///
    /// - `summaryCompletedAt`: the `completed_at` of the summary the outline
    ///   was made after. When the summary on disk has another value (a new
    ///   summary or a restore came first), nothing is written. An edit of the
    ///   summary keeps the value, so the outline is still written and the edit
    ///   and `summary_edited_at` stay. `nil` for an outline of an older
    ///   meeting: then `description.txt` is written only when it is missing.
    /// - The outline is written only when `transcript.txt` on disk still has
    ///   the outline's hash.
    /// - An outline the user edited on disk stays, unless
    ///   `replacesEditedOutline` (the user confirmed "Make a New Outline…").
    ///   Then the edited outline goes to `previous/outline-replaced.json`, in
    ///   the same step, for "Restore Previous Outline".
    @discardableResult
    static func saveOutline(
        _ result: SessionOutlineWriter.Result,
        in dir: URL,
        summaryCompletedAt: Date?,
        replacesEditedOutline: Bool = false,
        fileOps: SessionFileOps = .live,
    ) throws -> OutlineSave {
        var meta = readMeta(dir)
        var save = OutlineSave()
        if let summaryCompletedAt {
            guard isSummary(completedAt: summaryCompletedAt, in: meta) else { return save }
            save.description = result.description != nil
        } else {
            let url = dir.appendingPathComponent(SessionFiles.descriptionFile)
            save.description = result.description != nil && !FileManager.default.fileExists(atPath: url.path)
        }
        let transcript = try? Data(contentsOf: dir.appendingPathComponent(SessionFiles.transcriptFile))
        save.outline = transcript.map(SessionOutline.sha256) == result.outline.transcriptSHA256
        let edited = hasEditedOutline(dir)
        if edited, !replacesEditedOutline { save.outline = false }
        guard save.outline || save.description else { return save }

        try requireMetaSafeToWrite(dir)
        if save.outline {
            meta[outlineUsageKey] = result.usage.dict()
        }
        let metaData = try serializedMeta(meta)
        let outlineData = try result.outline.jsonData()
        let outlineURL = dir.appendingPathComponent(SessionOutline.fileName)
        try SessionFileTransaction.run(in: dir, ops: fileOps) { txn in
            if save.outline, edited {
                let previous = previousDir(dir)
                try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
                let replaced = replacedOutlineURL(dir)
                try txn.moveIfPresent(replaced, to: txn.work.appendingPathComponent("old-replaced"))
                try txn.move(outlineURL, to: replaced)
            }
            if save.outline {
                try txn.overwrite(outlineURL, with: outlineData)
                try txn.overwrite(dir.appendingPathComponent("meta.json"), with: metaData)
            }
            if save.description, let description = result.description {
                let url = dir.appendingPathComponent(SessionFiles.descriptionFile)
                try txn.overwrite(url, with: Data(description.utf8))
            }
        }
        SessionIndexWriter.shared.sessionChanged(dir)
        return save
    }

    /// Write `description.txt` for the summary saved at `summaryCompletedAt`.
    /// Returns `false`, and writes nothing, when the summary on disk is
    /// another one.
    @discardableResult
    static func saveDescription(_ description: String, in dir: URL, summaryCompletedAt: Date) throws -> Bool {
        guard isSummary(completedAt: summaryCompletedAt, in: readMeta(dir)) else { return false }
        try SessionFileOps.live.write(Data(description.utf8), dir.appendingPathComponent(SessionFiles.descriptionFile))
        SessionIndexWriter.shared.sessionChanged(dir)
        return true
    }

    /// True when the summary on disk is the one saved at `date`.
    static func isSummary(completedAt date: Date, in meta: [String: Any]) -> Bool {
        summaryCompletedAt(in: meta) == isoFormatter.string(from: date)
    }
}
