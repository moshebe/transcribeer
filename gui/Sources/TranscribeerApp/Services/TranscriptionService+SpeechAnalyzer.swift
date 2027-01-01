import CaptureCore
import Foundation
import os.log
import TranscribeerCore

private let timingLogger = Logger(subsystem: "com.transcribeer", category: "timing")

// MARK: - Apple SpeechAnalyzer (macOS 26+)

@MainActor
extension TranscriptionService {
    func transcribeSpeechAnalyzer(
        session: URL,
        config: AppConfig,
        timing: DualSourceTranscriber.TimingInfo,
        run: TranscriptionRun,
    ) async throws -> TranscriptResult {
        guard #available(macOS 26.0, *) else {
            throw SpeechAnalyzerError.unsupportedOS
        }
        disarmIdleTimer()
        run.begin()

        let onMicProgress: @Sendable (Double) -> Void = { value in
            Task { @MainActor in self.applyMicProgress(value, to: run) }
        }
        let onSysProgress: @Sendable (Double) -> Void = { value in
            Task { @MainActor in self.applySysProgress(value, to: run) }
        }

        defer {
            run.end()
            // The run stopped the timer. Start it again, or a WhisperKit model
            // from an earlier run stays in memory until the app quits.
            armIdleTimer(minutes: config.idleUnloadMinutes)
        }

        let output = try await SpeechAnalyzerTranscriber.transcribe(
            session: session,
            config: config,
            timing: timing,
            onMicProgress: onMicProgress,
            onSysProgress: onSysProgress,
            onSeparationStage: { stage in Task { @MainActor in run.speakerStage = stage } }
        )

        if config.language == "auto", let detected = output.detectedLanguage, !detected.isEmpty {
            run.detectedLanguage = detected
        }

        run.liveSegments = output.segments.map(Self.toLiveSegment)
        return TranscriptResult(output.segments)
    }

    /// Read `timing.json`. Without it, or when it is damaged, both sources
    /// start at the same time: they can then be apart by a part of a second,
    /// which is far better than no transcript. A damaged file is written to
    /// the system log and to `run.log`.
    func readTiming(from session: URL) -> DualSourceTranscriber.TimingInfo {
        let timingURL = session.appendingPathComponent("timing.json")
        guard FileManager.default.fileExists(atPath: timingURL.path) else {
            return .init(micStartEpoch: nil, sysStartEpoch: nil)
        }
        do {
            let metadata = try TimingMetadata.read(from: timingURL)
            return .init(micStartEpoch: metadata.micStartEpoch, sysStartEpoch: metadata.sysStartEpoch)
        } catch {
            timingLogger.warning("timing.json is damaged: \(error.localizedDescription, privacy: .private)")
            SessionLogger(logPath: session.appendingPathComponent("run.log"))
                .log("timing.json is damaged; both sources are taken to start at the same time")
            return .init(micStartEpoch: nil, sysStartEpoch: nil)
        }
    }
}
