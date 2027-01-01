import Foundation
import os.log
import TranscribeerSessions

private let resultsLogger = Logger(subsystem: "com.transcribeer", category: "session-results")

/// A pipeline stage that produces a result the user can lose: the transcript
/// or the summary. Each stage owns a set of files and `meta.json` keys that a
/// run replaces together.
enum PipelineStage: String, CaseIterable, Sendable {
    case transcription
    case summarization

    /// The result file. A stage "has a result" when this file exists.
    var resultFile: String {
        switch self {
        case .transcription: "transcript.txt"
        case .summarization: "summary.md"
        }
    }

    /// Every file a run of this stage writes, result file first.
    var files: [String] {
        switch self {
        case .transcription: [resultFile, SessionSegments.fileName]
        case .summarization: [resultFile, "description.txt", "outline.json"]
        }
    }

    /// The `meta.json` keys a run of this stage writes.
    var metaKeys: [String] {
        switch self {
        // The speaker names belong to the labels of one transcript: they go
        // into the previous version with it and come back on restore.
        case .transcription: ["language", "detected_language", "transcription_meta", SpeakerNames.metaKey]
        case .summarization: [
            "summarization_meta", SessionManager.summaryEditedKey, SessionManager.outlineUsageKey,
        ]
        }
    }
}

/// The last failed run of a session's pipeline. Persisted in `meta.json`
/// under `last_failure` so it survives an app restart, and cleared when the
/// user dismisses it or a later run of the same stage succeeds.
struct SessionFailure: Equatable, Sendable {
    let stage: PipelineStage
    let message: String
    let failedAt: Date

    /// Text for the History detail and the row tooltip.
    var title: String {
        switch stage {
        case .transcription: "Transcription failed"
        case .summarization: "Summarization failed"
        }
    }

    init(stage: PipelineStage, message: String, failedAt: Date = Date()) {
        self.stage = stage
        self.message = message
        self.failedAt = failedAt
    }

    init?(dict: [String: Any]) {
        guard let raw = dict["stage"] as? String,
              let stage = PipelineStage(rawValue: raw),
              let message = dict["message"] as? String
        else { return nil }
        let failedAt = (dict["failed_at"] as? String).flatMap(SessionManager.isoFormatter.date(from:))
        self.init(stage: stage, message: message, failedAt: failedAt ?? .distantPast)
    }

    func dict() -> [String: Any] {
        [
            "stage": stage.rawValue,
            "message": message,
            "failed_at": SessionManager.isoFormatter.string(from: failedAt),
        ]
    }
}

/// Errors from committing or restoring a stage result.
enum SessionResultError: LocalizedError {
    case noPreviousVersion

    var errorDescription: String? {
        switch self {
        case .noPreviousVersion: "There is no previous version to restore."
        }
    }
}

// MARK: - Result commit, previous version, failure record

/// A run never writes its result in place. It calls `commitResult` once, at
/// the end, with every file and `meta.json` value it produced. The commit
/// moves the current result into `previous/` (one level), then puts the new
/// files in place. A failed, cancelled or empty run never calls it, so the
/// current result stays untouched.
///
/// `previous/` holds the stage files under their usual names plus
/// `<stage>.json` with the stage's `meta.json` values. Readers of the session
/// format look only at the top-level files, so they ignore the folder.
extension SessionManager {
    static let previousFolder = "previous"

    static func previousDir(_ dir: URL) -> URL {
        dir.appendingPathComponent(previousFolder, isDirectory: true)
    }

    /// True when `stage` has a previous version the user can restore.
    static func hasPrevious(_ stage: PipelineStage, in dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: previousDir(dir).appendingPathComponent(stage.resultFile).path)
    }

    /// Replace the result of `stage` with `files` and `meta`, keeping the
    /// current result as the previous version.
    ///
    /// - `files`: file name → content. A stage file that is missing here (for
    ///   example `description.txt` when the description call failed) is
    ///   removed, so no file from the old run stays next to the new result.
    /// - `meta`: `meta.json` key → value; `nil` removes the key. Stage keys
    ///   not given keep their value.
    ///
    /// - `asNewVersion`: `false` replaces the current result in place and
    ///   leaves the previous version as it is: the new files are the same
    ///   result, changed by a later step (speaker separation).
    /// - `sideFiles`: files outside the stage (file name → content), written
    ///   in the same step. They never go into the previous version.
    /// - `removedSideFiles`: files outside the stage removed in the same step.
    ///
    /// Also clears a recorded failure of `stage`. All or nothing: on an I/O
    /// error every step is undone and the error is thrown.
    static func commitResult(
        _ stage: PipelineStage,
        in dir: URL,
        files: [String: String],
        meta: [String: Any?],
        asNewVersion: Bool = true,
        sideFiles: [String: String] = [:],
        removedSideFiles: [String] = [],
        fileOps: SessionFileOps = .live,
    ) throws {
        try requireMetaSafeToWrite(dir)
        let fm = FileManager.default
        let current = readMeta(dir)
        var updated = current
        for (key, value) in meta {
            updated[key] = value
        }
        if failure(in: updated)?.stage == stage {
            updated.removeValue(forKey: failureKey)
        }
        let metaData = try serializedMeta(updated)
        let hasResult = fm.fileExists(atPath: dir.appendingPathComponent(stage.resultFile).path)

        try SessionFileTransaction.run(in: dir, ops: fileOps) { txn in
            // Everything new is written before anything existing moves.
            var staged: [(URL, URL)] = []
            for (name, text) in files.sorted(by: { $0.key < $1.key }) {
                staged.append((try txn.stage(Data(text.utf8), as: "new-\(name)"), dir.appendingPathComponent(name)))
            }
            let stageMeta = try serializedMeta(current.filter { stage.metaKeys.contains($0.key) })

            if hasResult, asNewVersion {
                let previous = previousDir(dir)
                try fm.createDirectory(at: previous, withIntermediateDirectories: true)
                for url in previousFiles(stage, in: dir) {
                    try txn.move(url, to: txn.work.appendingPathComponent("old-\(url.lastPathComponent)"))
                }
                try txn.overwrite(previous.appendingPathComponent(stageMetaFile(stage)), with: stageMeta)
                for name in stage.files {
                    try txn.moveIfPresent(dir.appendingPathComponent(name), to: previous.appendingPathComponent(name))
                }
            } else {
                // In place, or stale stage files without a result (e.g. a lone description).
                for name in stage.files {
                    try txn.moveIfPresent(
                        dir.appendingPathComponent(name),
                        to: txn.work.appendingPathComponent("stale-\(name)"),
                    )
                }
            }
            for (temp, dest) in staged {
                try txn.move(temp, to: dest)
            }
            for (name, text) in sideFiles.sorted(by: { $0.key < $1.key }) {
                try txn.overwrite(dir.appendingPathComponent(name), with: Data(text.utf8))
            }
            for name in removedSideFiles.sorted() where sideFiles[name] == nil {
                let gone = txn.work.appendingPathComponent("gone-\(name)")
                try txn.moveIfPresent(dir.appendingPathComponent(name), to: gone)
            }
            try txn.overwrite(dir.appendingPathComponent("meta.json"), with: metaData)
        }
        SessionIndexWriter.shared.sessionChanged(dir)
    }

    /// Swap the current result of `stage` with its previous version, so a
    /// second restore undoes the first. All or nothing, like `commitResult`.
    ///
    /// The outline belongs to the transcript: a summary restore keeps an
    /// `outline.json` that matches `transcript.txt` or that the user edited,
    /// with its `outline_meta`, and the previous version keeps its own.
    static func restorePrevious(_ stage: PipelineStage, in dir: URL, fileOps: SessionFileOps = .live) throws {
        guard hasPrevious(stage, in: dir) else { throw SessionResultError.noPreviousVersion }
        try requireMetaSafeToWrite(dir)
        let keepsOutline = stage == .summarization && keptOutlineText(dir) != nil
        let files = stage.files.filter { !keepsOutline || $0 != SessionOutline.fileName }
        let metaKeys = stage.metaKeys.filter { !keepsOutline || $0 != outlineUsageKey }
        let previous = previousDir(dir)
        var data = readMeta(dir)
        let stored = readStageMeta(stage, in: dir)
        var currentStageMeta = data.filter { metaKeys.contains($0.key) }
        if keepsOutline, let storedOutline = stored[outlineUsageKey] {
            currentStageMeta[outlineUsageKey] = storedOutline
        }
        let currentStageData = try serializedMeta(currentStageMeta)
        for key in metaKeys {
            data[key] = stored[key]
        }
        let metaData = try serializedMeta(data)

        try SessionFileTransaction.run(in: dir, ops: fileOps) { txn in
            // Current → work, previous → current, work → previous.
            for name in files {
                try txn.moveIfPresent(dir.appendingPathComponent(name), to: txn.work.appendingPathComponent(name))
            }
            for name in files {
                try txn.moveIfPresent(previous.appendingPathComponent(name), to: dir.appendingPathComponent(name))
            }
            for name in files {
                try txn.moveIfPresent(txn.work.appendingPathComponent(name), to: previous.appendingPathComponent(name))
            }
            try txn.overwrite(previous.appendingPathComponent(stageMetaFile(stage)), with: currentStageData)
            try txn.overwrite(dir.appendingPathComponent("meta.json"), with: metaData)
        }
        SessionIndexWriter.shared.sessionChanged(dir)
    }

    /// Delete the previous version of `stage`, e.g. when the current
    /// result changes shape (split) or is removed (retention).
    static func discardPrevious(_ stage: PipelineStage, in dir: URL) {
        for url in previousFiles(stage, in: dir) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Files that hold the previous version of `stage`, if any.
    static func previousFiles(_ stage: PipelineStage, in dir: URL) -> [URL] {
        let previous = previousDir(dir)
        return (stage.files + [stageMetaFile(stage)])
            .map(previous.appendingPathComponent)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Failure record

    static let failureKey = "last_failure"

    static func lastFailure(_ dir: URL) -> SessionFailure? {
        failure(in: readMeta(dir))
    }

    static func failure(in meta: [String: Any]) -> SessionFailure? {
        (meta[failureKey] as? [String: Any]).flatMap(SessionFailure.init(dict:))
    }

    /// Best effort: a failure record that can't be written is logged.
    static func recordFailure(_ dir: URL, _ failure: SessionFailure) {
        var data = readMeta(dir)
        data[failureKey] = failure.dict()
        saveMeta(dir, data)
    }

    static func clearFailure(_ dir: URL) {
        var data = readMeta(dir)
        guard data.removeValue(forKey: failureKey) != nil else { return }
        saveMeta(dir, data)
    }

    // MARK: Helpers

    private static func saveMeta(_ dir: URL, _ data: [String: Any]) {
        // Logged inside; writing now would lose the file's fields.
        guard metaIsSafeToWrite(dir) else { return }
        do {
            try SessionFileOps.live.write(serializedMeta(data), dir.appendingPathComponent("meta.json"))
        } catch {
            resultsLogger.error("meta.json write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Same encoding as `writeMeta`, but throws instead of dropping the write.
    static func serializedMeta(_ data: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
    }

    private static func stageMetaFile(_ stage: PipelineStage) -> String {
        "\(stage.rawValue).json"
    }

    static func readStageMeta(_ stage: PipelineStage, in dir: URL) -> [String: Any] {
        let url = previousDir(dir).appendingPathComponent(stageMetaFile(stage))
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return json
    }
}
