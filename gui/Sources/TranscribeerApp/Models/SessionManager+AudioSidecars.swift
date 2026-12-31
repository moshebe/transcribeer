import Foundation
import os
import TranscribeerCore

private let logger = Logger(subsystem: "com.transcribeer", category: "AudioSidecars")

extension SessionManager {
    struct AudioSidecarCleanup: Equatable {
        let removedFiles: [String]
        let bytesFreed: UInt64
    }

    /// Remove raw capture CAFs only after each source has a compressed M4A replacement.
    ///
    /// The mixed `audio.m4a` is not enough: retranscription needs per-source
    /// audio to preserve speaker labels. Raw CAFs are deleted per source only
    /// when `audio.mic.m4a` / `audio.sys.m4a` exists, is non-empty, and its
    /// length is within `maxSidecarDurationDrift` of the raw CAF. A short
    /// copy (for example from a crash-damaged CAF) keeps the CAF, the only
    /// full copy.
    @discardableResult
    static func removeCaptureAudioSidecars(in dir: URL) -> AudioSidecarCleanup {
        let fileManager = FileManager.default
        var removedFiles: [String] = []
        var bytesFreed: UInt64 = 0

        for sidecar in captureAudioSidecars {
            let raw = dir.appendingPathComponent(sidecar.raw)
            let compressed = dir.appendingPathComponent(sidecar.compressed)
            guard fileManager.fileExists(atPath: raw.path), SourceAudioFiles.isNonEmpty(compressed) else {
                continue
            }
            guard compressedMatchesRaw(raw: raw, compressed: compressed) else { continue }

            let size = SourceAudioFiles.byteCount(raw)
            do {
                try fileManager.removeItem(at: raw)
                removedFiles.append(sidecar.raw)
                bytesFreed += size
            } catch {
                continue
            }
        }

        return AudioSidecarCleanup(removedFiles: removedFiles, bytesFreed: bytesFreed)
    }

    /// Largest accepted length difference between a raw CAF and its
    /// compressed copy.
    static let maxSidecarDurationDrift: TimeInterval = 1

    /// Pure rule: both lengths are known and differ by at most
    /// `maxSidecarDurationDrift`.
    static func sidecarDurationsMatch(raw: Double?, compressed: Double?) -> Bool {
        guard let raw, let compressed else { return false }
        return abs(raw - compressed) <= maxSidecarDurationDrift
    }

    private static func compressedMatchesRaw(raw: URL, compressed: URL) -> Bool {
        let rawSeconds = SourceAudioFiles.durationSeconds(raw)
        let compressedSeconds = SourceAudioFiles.durationSeconds(compressed)
        guard sidecarDurationsMatch(raw: rawSeconds, compressed: compressedSeconds) else {
            logger.error(
                """
                keeping \(raw.lastPathComponent, privacy: .public): compressed length \
                \(compressedSeconds ?? -1, privacy: .public) s, raw \
                \(rawSeconds ?? -1, privacy: .public) s, \
                session=\(raw.deletingLastPathComponent().lastPathComponent, privacy: .public)
                """
            )
            return false
        }
        return true
    }

    private static let captureAudioSidecars: [(raw: String, compressed: String)] = [
        (raw: "audio.mic.caf", compressed: "audio.mic.m4a"),
        (raw: "audio.sys.caf", compressed: "audio.sys.m4a"),
    ]
}
