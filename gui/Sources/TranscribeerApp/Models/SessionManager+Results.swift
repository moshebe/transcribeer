import Foundation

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
        case .transcription: [resultFile]
        case .summarization: [resultFile, "description.txt"]
        }
    }

    /// The `meta.json` keys a run of this stage writes.
    var metaKeys: [String] {
        switch self {
        case .transcription: ["language", "detected_language", "transcription_meta"]
        case .summarization: ["summarization_meta"]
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
    /// Also clears a recorded failure of `stage`.
    static func commitResult(
        _ stage: PipelineStage,
        in dir: URL,
        files: [String: String],
        meta: [String: Any?],
    ) throws {
        let fm = FileManager.default
        // Write the new content first, so an I/O error leaves everything as it was.
        var staged: [(temp: URL, dest: URL)] = []
        do {
            for (name, text) in files.sorted(by: { $0.key < $1.key }) {
                let temp = dir.appendingPathComponent(".\(name).new")
                try text.write(to: temp, atomically: true, encoding: .utf8)
                staged.append((temp, dir.appendingPathComponent(name)))
            }
        } catch {
            for item in staged { try? fm.removeItem(at: item.temp) }
            throw error
        }

        var data = readMeta(dir)
        if fm.fileExists(atPath: dir.appendingPathComponent(stage.resultFile).path) {
            try movePrevious(stage, in: dir, meta: data)
        }
        for name in stage.files {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        for item in staged {
            try fm.moveItem(at: item.temp, to: item.dest)
        }

        for (key, value) in meta {
            data[key] = value
        }
        if failure(in: data)?.stage == stage {
            data.removeValue(forKey: failureKey)
        }
        writeMeta(dir, data)
    }

    /// Swap the current result of `stage` with its previous version, so a
    /// second restore undoes the first.
    static func restorePrevious(_ stage: PipelineStage, in dir: URL) throws {
        guard hasPrevious(stage, in: dir) else { throw SessionResultError.noPreviousVersion }
        let fm = FileManager.default
        let previous = previousDir(dir)
        let swap = previous.appendingPathComponent(".swap", isDirectory: true)
        try? fm.removeItem(at: swap)
        try fm.createDirectory(at: swap, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: swap) }

        // Current → swap, previous → current, swap → previous.
        for name in stage.files {
            try moveIfPresent(dir.appendingPathComponent(name), to: swap.appendingPathComponent(name))
        }
        for name in stage.files {
            try moveIfPresent(previous.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
        for name in stage.files {
            try moveIfPresent(swap.appendingPathComponent(name), to: previous.appendingPathComponent(name))
        }

        var data = readMeta(dir)
        let stored = readStageMeta(stage, in: dir)
        try writeStageMeta(stage, in: dir, values: data)
        for key in stage.metaKeys {
            data[key] = stored[key]
        }
        writeMeta(dir, data)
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
        return (stage.files + ["\(stage.rawValue).json"])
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

    static func recordFailure(_ dir: URL, _ failure: SessionFailure) {
        var data = readMeta(dir)
        data[failureKey] = failure.dict()
        writeMeta(dir, data)
    }

    static func clearFailure(_ dir: URL) {
        var data = readMeta(dir)
        guard data.removeValue(forKey: failureKey) != nil else { return }
        writeMeta(dir, data)
    }

    // MARK: Helpers

    private static func movePrevious(_ stage: PipelineStage, in dir: URL, meta: [String: Any]) throws {
        let previous = previousDir(dir)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        discardPrevious(stage, in: dir)
        for name in stage.files {
            try moveIfPresent(dir.appendingPathComponent(name), to: previous.appendingPathComponent(name))
        }
        try writeStageMeta(stage, in: dir, values: meta)
    }

    private static func moveIfPresent(_ source: URL, to dest: URL) throws {
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try FileManager.default.moveItem(at: source, to: dest)
    }

    private static func readStageMeta(_ stage: PipelineStage, in dir: URL) -> [String: Any] {
        let url = previousDir(dir).appendingPathComponent("\(stage.rawValue).json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return json
    }

    private static func writeStageMeta(_ stage: PipelineStage, in dir: URL, values: [String: Any]) throws {
        let subset = values.filter { stage.metaKeys.contains($0.key) }
        let data = try JSONSerialization.data(withJSONObject: subset, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: previousDir(dir).appendingPathComponent("\(stage.rawValue).json"), options: .atomic)
    }
}
