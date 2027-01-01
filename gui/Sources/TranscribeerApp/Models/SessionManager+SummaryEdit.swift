import Foundation

/// Errors from saving a summary that the user edited.
enum SummaryEditError: LocalizedError {
    case summaryMissing

    var errorDescription: String? {
        switch self {
        case .summaryMissing: "The summary file is gone, so the edit was not saved."
        }
    }
}

// MARK: - Summary edited by the user

/// The user can edit `summary.md` on the Summary tab. An edit writes the file
/// in place and records the time in `meta.json` under `summary_edited_at`.
/// The key is a summarization stage key, so it moves to `previous/` with the
/// edited text when a new summary replaces it, and comes back on restore.
extension SessionManager {
    static let summaryEditedKey = "summary_edited_at"

    static func summaryEditedAt(in meta: [String: Any]) -> Date? {
        (meta[summaryEditedKey] as? String).flatMap(isoFormatter.date(from:))
    }

    /// Write `text` to `summary.md` and mark the summary as edited. Does
    /// nothing when the file already holds `text`, so opening and closing the
    /// editor never changes a file. All or nothing: on an error the file and
    /// `meta.json` stay as they were.
    static func saveEditedSummary(
        _ text: String,
        in dir: URL,
        at date: Date = Date(),
        fileOps: SessionFileOps = .live,
    ) throws {
        let url = dir.appendingPathComponent(PipelineStage.summarization.resultFile)
        // Compare bytes: `String ==` treats some different byte forms as equal.
        guard let current = try? Data(contentsOf: url) else { throw SummaryEditError.summaryMissing }
        let data = Data(text.utf8)
        guard current != data else { return }
        try requireMetaSafeToWrite(dir)
        var meta = readMeta(dir)
        meta[summaryEditedKey] = isoFormatter.string(from: date)
        let metaData = try serializedMeta(meta)
        try SessionFileTransaction.run(in: dir, ops: fileOps) { txn in
            try txn.overwrite(url, with: data)
            try txn.overwrite(dir.appendingPathComponent("meta.json"), with: metaData)
        }
    }
}
