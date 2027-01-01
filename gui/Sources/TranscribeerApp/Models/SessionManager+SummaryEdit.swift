import Foundation
import TranscribeerSessions

/// Errors from saving a summary that the user edited.
enum SummaryEditError: LocalizedError {
    case summaryMissing
    /// Another summary is on disk than the one the edit started from.
    case summaryReplaced

    var errorDescription: String? {
        switch self {
        case .summaryMissing: "The summary file is gone, so the edit was not saved."
        case .summaryReplaced: "A new summary was saved while you edited, so your text was not saved."
        }
    }
}

/// Why a save of the summary editor's text did not happen.
enum SummarySaveFailure: Equatable {
    /// The text is not saved; the message says why.
    case error(String)
    /// Another summary is on disk than the one the edit started from. The
    /// user decides what to do with the text.
    case replaced

    var message: String {
        switch self {
        case .error(let message): message
        case .replaced: SummaryEditError.summaryReplaced.localizedDescription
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

    /// The summary an edit started from: the `completed_at` of its
    /// `summarization_meta`, `nil` for a summary without one. An edit keeps
    /// the value; a new summary, a restore or a put-back changes it.
    struct SummaryBase: Equatable {
        var completedAt: String?

        init(completedAt: String?) {
            self.completedAt = completedAt
        }

        init(meta: [String: Any]) {
            completedAt = SessionManager.summaryCompletedAt(in: meta)
        }
    }

    static func summaryEditedAt(in meta: [String: Any]) -> Date? {
        (meta[summaryEditedKey] as? String).flatMap(isoFormatter.date(from:))
    }

    /// `completed_at` of the summary in `meta`, as written.
    static func summaryCompletedAt(in meta: [String: Any]) -> String? {
        (meta["summarization_meta"] as? [String: Any])?["completed_at"] as? String
    }

    /// Write `text` to `summary.md` and mark the summary as edited. Does
    /// nothing when the file already holds `text`, so opening and closing the
    /// editor never changes a file. All or nothing: on an error the file and
    /// `meta.json` stay as they were.
    ///
    /// `base`: the summary the edit started from. When the summary on disk is
    /// another one, nothing is written (`SummaryEditError.summaryReplaced`).
    static func saveEditedSummary(
        _ text: String,
        in dir: URL,
        basedOn base: SummaryBase? = nil,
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
        if let base, SummaryBase(meta: meta) != base { throw SummaryEditError.summaryReplaced }
        meta[summaryEditedKey] = isoFormatter.string(from: date)
        let metaData = try serializedMeta(meta)
        try SessionFileTransaction.run(in: dir, ops: fileOps) { txn in
            try txn.overwrite(url, with: data)
            try txn.overwrite(dir.appendingPathComponent("meta.json"), with: metaData)
        }
    }

    /// The user's text replaces the summary on disk as a new version: the
    /// summary on disk, with its description, goes to the previous version.
    /// The text has no `summarization_meta`: no AI wrote it. An outline that
    /// matches the transcript or that the user edited stays, as with a new summary.
    static func commitEditedSummary(_ text: String, in dir: URL, at date: Date = Date()) throws {
        var files = [PipelineStage.summarization.resultFile: text]
        var meta: [String: Any?] = [
            "summarization_meta": nil,
            summaryEditedKey: isoFormatter.string(from: date),
        ]
        if let outline = keptOutlineText(dir) {
            files[SessionOutline.fileName] = outline
        } else {
            meta.updateValue(nil, forKey: outlineUsageKey)
        }
        try commitResult(.summarization, in: dir, files: files, meta: meta)
    }
}
