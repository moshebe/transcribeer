import CaptureCore
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "RecordingRecovery")

/// Finishes recordings that a crash, quit or logout interrupted.
///
/// Such a session has its CAF sidecars (`audio.mic.caf`, `audio.sys.caf`) but
/// no mixed `audio.m4a`, because the mix runs only after a normal stop. At
/// launch this mixes the sidecars into `audio.m4a`, so the session shows in
/// History with a Transcribe action. It never transcribes and never deletes.
enum RecordingRecovery {
    /// The mix is written here first and renamed to `audio.m4a` when it is
    /// complete, so a crash during recovery cannot leave a half `audio.m4a`
    /// that blocks the next try.
    static let partialMixName = "audio.recovering.m4a"

    enum RecoveryError: LocalizedError {
        case noAudio

        var errorDescription: String? {
            switch self {
            case .noAudio: "The capture files hold no readable audio."
            }
        }
    }

    // MARK: - Detection

    /// True when `dir` holds an interrupted recording: a capture sidecar over
    /// the size threshold, no `audio.m4a` or `audio.wav`, and a start at least
    /// `minAge` ago (so a recording in progress is never touched).
    static func needsRecovery(dir: URL, now: Date = Date(), minAge: TimeInterval = 60) -> Bool {
        let fileManager = FileManager.default
        for name in ["audio.m4a", "audio.wav"]
            where fileManager.fileExists(atPath: dir.appendingPathComponent(name).path) {
            return false
        }
        guard SessionManager.hasRecoverableCapture(in: dir) else { return false }
        return now.timeIntervalSince(SessionManager.referenceDate(of: dir)) >= minAge
    }

    /// Session folders under `sessionsDir` that need recovery. A missing
    /// folder (for example, an unmounted volume) gives an empty list.
    static func candidates(
        sessionsDir: String,
        now: Date = Date(),
        minAge: TimeInterval = 60,
    ) -> [URL] {
        let dir = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles,
        ) else { return [] }
        return contents
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .filter { needsRecovery(dir: $0, now: now, minAge: minAge) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Recovery

    /// Mix the sidecars of each session in `dirs` into `audio.m4a`. Runs the
    /// mix on the calling thread: call it off the main actor. A failed session
    /// keeps its sidecars and is logged. Returns the recovered sessions.
    static func recoverAll(_ dirs: [URL]) -> [URL] {
        dirs.filter { dir in
            do {
                try recover(sessionDir: dir)
                logger.info("recovered session=\(dir.lastPathComponent, privacy: .public)")
                return true
            } catch {
                logger.error(
                    """
                    recovery failed session=\(dir.lastPathComponent, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """
                )
                return false
            }
        }
    }

    /// Mix one session's sidecars into `audio.m4a`. Uses `timing.json` when
    /// it exists; an interrupted recording usually has none, and the mixer
    /// then aligns both sources at their start. A missing sidecar is skipped
    /// by the mixer.
    static func recover(sessionDir: URL) throws {
        let fileManager = FileManager.default
        let partialURL = sessionDir.appendingPathComponent(partialMixName)
        let finalURL = sessionDir.appendingPathComponent("audio.m4a")
        if fileManager.fileExists(atPath: partialURL.path) {
            try fileManager.removeItem(at: partialURL)
        }

        let timingURL = sessionDir.appendingPathComponent("timing.json")
        let timing = (try? TimingMetadata.read(from: timingURL)) ?? TimingMetadata()

        try AudioMixer().mix(
            micURL: sessionDir.appendingPathComponent("audio.mic.caf"),
            sysURL: sessionDir.appendingPathComponent("audio.sys.caf"),
            timing: timing,
            outputURL: partialURL,
        )

        let size = (try? fileManager.attributesOfItem(atPath: partialURL.path)[.size] as? UInt64) ?? 0
        guard size > 0 else {
            try? fileManager.removeItem(at: partialURL)
            throw RecoveryError.noAudio
        }
        try fileManager.moveItem(at: partialURL, to: finalURL)
    }
}

// MARK: - Launch

extension RecordingRecovery {
    /// Recover `candidates` off the main actor, one at a time, then post one
    /// notification for the sessions that were recovered.
    static func runAtLaunch(candidates: [URL]) async {
        guard !candidates.isEmpty else { return }
        logger.info("launch: \(candidates.count, privacy: .public) interrupted recording(s) to recover")
        let recovered = await Task.detached(priority: .utility) {
            recoverAll(candidates)
        }.value
        guard !recovered.isEmpty else { return }
        let name = recovered.count == 1 ? recovered.first.map(SessionManager.displayName) : nil
        NotificationManager.notifyRecovered(sessionPaths: recovered.map(\.path), sessionName: name)
    }
}
