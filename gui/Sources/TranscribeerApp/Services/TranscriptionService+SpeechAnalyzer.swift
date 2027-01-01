import CaptureCore
import Foundation
import TranscribeerCore

// MARK: - Apple SpeechAnalyzer (macOS 26+)

@MainActor
extension TranscriptionService {
    func transcribeSpeechAnalyzer(
        session: URL,
        config: AppConfig,
        timing: DualSourceTranscriber.TimingInfo,
        run: TranscriptionRun,
    ) async throws -> String {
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
            onSeparatingSpeakers: { Task { @MainActor in run.isSeparatingSpeakers = true } }
        )

        if config.language == "auto", let detected = output.detectedLanguage, !detected.isEmpty {
            run.detectedLanguage = detected
        }

        run.liveSegments = output.segments.map(Self.toLiveSegment)
        return TranscriptFormatter.formatDual(output.segments)
    }

    /// Read `timing.json` if present. Returns nil-anchored timing when the
    /// file is missing; throws when the file exists but cannot be parsed so
    /// data corruption is surfaced rather than masked.
    func readTiming(from session: URL) throws -> DualSourceTranscriber.TimingInfo {
        let timingURL = session.appendingPathComponent("timing.json")
        guard FileManager.default.fileExists(atPath: timingURL.path) else {
            return .init(micStartEpoch: nil, sysStartEpoch: nil)
        }
        let metadata = try TimingMetadata.read(from: timingURL)
        return .init(
            micStartEpoch: metadata.micStartEpoch,
            sysStartEpoch: metadata.sysStartEpoch
        )
    }
}
