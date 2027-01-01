import CaptureCore
import Foundation
import os
import TranscribeerCore

private let logger = Logger(subsystem: "com.transcribeer", category: "RecordingRecovery")

/// Finishes recordings that a crash, quit or logout interrupted.
///
/// Such a session has its CAF sidecars (`audio.mic.caf`, `audio.sys.caf`) but
/// no mixed `audio.m4a`, because the mix runs only after a normal stop. At
/// launch this mixes the sidecars into `audio.m4a`, so the session shows in
/// History with a Transcribe action. It never transcribes and never deletes.
enum RecordingRecovery {
    /// Every mix (after a normal stop and in recovery) is written here first
    /// and renamed to `audio.m4a` only when it is complete. A crash or quit
    /// during a mix then leaves no half `audio.m4a`: the session stays a
    /// recovery candidate. `SessionFiles` never reads this name as audio.
    static let partialMixName = "audio.recovering.m4a"

    /// Stand-in for `AudioMixer.mix` in tests: mic, sys, timing, output.
    typealias MixFunction = (_ mic: URL, _ sys: URL, _ timing: TimingMetadata, _ output: URL) throws -> Void

    /// Largest accepted difference between the mix length and the length
    /// the sources give.
    static let durationTolerance: TimeInterval = 1

    enum RecoveryError: LocalizedError {
        case noAudio
        case incompleteMix(expected: Double, actual: Double)

        var errorDescription: String? {
            switch self {
            case .noAudio:
                "The capture files hold no readable audio."
            case let .incompleteMix(expected, actual):
                String(format: "The mix is %.1f s long, but the recording is %.1f s.", actual, expected)
            }
        }
    }

    // MARK: - Detection

    /// True when `dir` holds an interrupted recording: a capture sidecar over
    /// the size threshold, no `audio.m4a` or `audio.wav`, a start at least
    /// `minAge` ago, and no capture file written in the last
    /// `SessionManager.captureQuietPeriod`. The last rule keeps a recording
    /// or mix in progress (in this or another app instance) untouched.
    static func needsRecovery(dir: URL, now: Date = Date(), minAge: TimeInterval = 60) -> Bool {
        let fileManager = FileManager.default
        for name in ["audio.m4a", "audio.wav"]
            where fileManager.fileExists(atPath: dir.appendingPathComponent(name).path) {
            return false
        }
        guard SessionManager.hasRecoverableCapture(in: dir),
              !SessionManager.isCaptureBeingWritten(in: dir, now: now)
        else { return false }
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
                SessionIndexWriter.shared.sessionChanged(dir)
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
    /// it exists (the recorder writes it as soon as both sources start); a
    /// missing effective sys rate is estimated when that is safe. Without
    /// `timing.json` the mixer aligns both sources at their start. A missing
    /// sidecar is skipped by the mixer. Call only when `needsRecovery` is
    /// true: it replaces a stale partial mix.
    static func recover(sessionDir: URL) throws {
        let partialURL = sessionDir.appendingPathComponent(partialMixName)
        if FileManager.default.fileExists(atPath: partialURL.path) {
            try FileManager.default.removeItem(at: partialURL)
        }
        let timingURL = sessionDir.appendingPathComponent("timing.json")
        let timing = (try? TimingMetadata.read(from: timingURL)) ?? TimingMetadata()
        try mixSidecars(in: sessionDir, timing: withEstimatedSysRate(timing, sessionDir: sessionDir))
    }

    /// Mix `audio.mic.caf` + `audio.sys.caf` to `partialMixName`, check that
    /// its length is within `durationTolerance` of the longest source, then
    /// rename it to `audio.m4a`. On any failure no `audio.m4a` is written
    /// and the sidecars stay. Runs on the calling thread. `mix` replaces
    /// `AudioMixer.mix` in tests.
    static func mixSidecars(
        in sessionDir: URL,
        timing: TimingMetadata,
        mix: MixFunction? = nil,
    ) throws {
        let fileManager = FileManager.default
        let micURL = sessionDir.appendingPathComponent("audio.mic.caf")
        let sysURL = sessionDir.appendingPathComponent("audio.sys.caf")
        let partialURL = sessionDir.appendingPathComponent(partialMixName)
        let mixer = AudioMixer()

        if let mix {
            try mix(micURL, sysURL, timing, partialURL)
        } else {
            try mixer.mix(micURL: micURL, sysURL: sysURL, timing: timing, outputURL: partialURL)
        }

        let size = (try? fileManager.attributesOfItem(atPath: partialURL.path)[.size] as? UInt64) ?? 0
        guard size > 0 else {
            try? fileManager.removeItem(at: partialURL)
            throw RecoveryError.noAudio
        }
        let expected = mixer.expectedOutputSeconds(micURL: micURL, sysURL: sysURL, timing: timing)
        let actual = SourceAudioFiles.durationSeconds(partialURL) ?? 0
        guard abs(actual - expected) <= durationTolerance else {
            // Keep the partial file for inspection; the next recovery replaces it.
            throw RecoveryError.incompleteMix(expected: expected, actual: actual)
        }
        try fileManager.moveItem(at: partialURL, to: sessionDir.appendingPathComponent("audio.m4a"))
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

    /// A crash shortly before this launch leaves CAFs written less than
    /// `SessionManager.captureQuietPeriod` ago, so they were not candidates
    /// at launch. Wait for the period to pass, then recover what is ready.
    static func recheckAfterQuietPeriod(sessionsDir: String) async {
        try? await Task.sleep(for: .seconds(SessionManager.captureQuietPeriod + 10))
        await runAtLaunch(candidates: candidates(sessionsDir: sessionsDir))
    }
}
