import Foundation
import os
import TranscribeerSessions

private let damagedLogger = Logger(subsystem: "com.transcribeer", category: "session-meta")

extension SessionManager {
    /// Keep a copy of a `meta.json` that exists but does not parse, before a
    /// writer replaces it.
    ///
    /// Readers treat a damaged file as empty so the session still lists, and
    /// each writer reads, changes one key and saves. Without this copy the
    /// first write after the damage would save that one key and drop every
    /// other field for good. The copy is `meta.damaged-<timestamp>.json`;
    /// after the write the file parses again, so this runs once.
    static func preserveDamagedMeta(_ dir: URL) {
        let path = dir.appendingPathComponent(SessionFiles.metaFile)
        // A missing or empty file has nothing to keep.
        guard let data = try? Data(contentsOf: path), !data.isEmpty else { return }
        if (try? JSONSerialization.jsonObject(with: data)) is [String: Any] { return }

        let stamp = damagedStampFormatter.string(from: Date())
        let backup = dir.appendingPathComponent("meta.damaged-\(stamp).json")
        do {
            try FileManager.default.copyItem(at: path, to: backup)
            damagedLogger.warning("meta.json did not parse; kept a copy as \(backup.lastPathComponent, privacy: .public)")
        } catch {
            damagedLogger.error("meta.json copy failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let damagedStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}
