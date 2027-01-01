import Foundation
import os
import TranscribeerSessions

private let damagedLogger = Logger(subsystem: "com.transcribeer", category: "session-meta")

extension SessionManager {
    /// Thrown by result writers when `meta.json` exists but can be neither
    /// read nor kept as a copy, so a write would lose its fields.
    struct MetaUnsafeToWriteError: LocalizedError {
        var errorDescription: String? {
            "The session's meta.json could not be read, so it was not changed. Try again later."
        }
    }

    /// True when a writer may replace `meta.json`.
    ///
    /// Readers treat a damaged or unreadable file as empty so the session
    /// still lists, and each writer reads, changes one key and saves. Saving
    /// over such a file would drop every other field for good, so:
    /// - a missing or empty file, or one that parses, may be written;
    /// - a file that reads but does not parse is copied to
    ///   `meta.damaged-<timestamp>.json` first, and may be written once the
    ///   copy exists (after the write it parses again, so this runs once);
    /// - a file that cannot be read (a read error, a cloud file not yet
    ///   downloaded) or cannot be copied (a full disk) must not be written.
    static func metaIsSafeToWrite(_ dir: URL) -> Bool {
        let path = dir.appendingPathComponent(SessionFiles.metaFile)
        guard FileManager.default.fileExists(atPath: path.path) else { return true }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            damagedLogger.error("meta.json unreadable, not written: \(error.localizedDescription, privacy: .public)")
            return false
        }
        if data.isEmpty { return true }
        if (try? JSONSerialization.jsonObject(with: data)) is [String: Any] { return true }

        let stamp = damagedStampFormatter.string(from: Date())
        let backup = dir.appendingPathComponent("meta.damaged-\(stamp).json")
        do {
            try FileManager.default.copyItem(at: path, to: backup)
            damagedLogger.warning("meta.json did not parse; kept a copy as \(backup.lastPathComponent, privacy: .public)")
            return true
        } catch {
            damagedLogger.error("meta.json copy failed, not written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// `metaIsSafeToWrite`, as an error for the writers that throw.
    static func requireMetaSafeToWrite(_ dir: URL) throws {
        guard metaIsSafeToWrite(dir) else { throw MetaUnsafeToWriteError() }
    }

    static let damagedStampFormat = "yyyyMMdd-HHmmss"

    private static let damagedStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = damagedStampFormat
        return formatter
    }()
}
