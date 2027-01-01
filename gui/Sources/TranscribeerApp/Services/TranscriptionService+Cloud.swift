import CaptureCore
import Foundation
import TranscribeerCore

// MARK: - Cloud (OpenAI / Gemini)

@MainActor
extension TranscriptionService {
    /// Cloud-backend equivalent of the local dual-source path. Calls the API
    /// once per present audio source, then labels the speakers, applies
    /// wall-clock offsets and interleaves by start time with the same rules
    /// as the local path (`DualSourceTranscriber.labelAndMerge`).
    func transcribeCloud(
        session: URL,
        config: AppConfig,
        timing: DualSourceTranscriber.TimingInfo,
        backend: TranscriptionBackend,
        run: TranscriptionRun,
    ) async throws -> String {
        disarmIdleTimer()

        let micURL = SourceAudioFiles.preferredURL(in: session, source: .mic)
        let sysURL = SourceAudioFiles.preferredURL(in: session, source: .sys)
        let mixedURL = session.appendingPathComponent("audio.m4a")
        let hasMic = micURL != nil
        let hasSys = sysURL != nil
        let hasMixed = FileManager.default.fileExists(atPath: mixedURL.path)

        let model = config.cloudTranscriptionModel(for: backend)

        run.begin(mic: hasMic, sys: hasSys)
        run.cloudBackendName = backend.displayName

        let onMicProgress: @Sendable (CloudProgressTracker.Snapshot) -> Void = { snap in
            Task { @MainActor in run.applyMicSnapshot(snap) }
        }
        let onSysProgress: @Sendable (CloudProgressTracker.Snapshot) -> Void = { snap in
            Task { @MainActor in run.applySysSnapshot(snap) }
        }
        let dualCfg = CloudTranscriptionCoordinator.DualConfig(
            backend: backend,
            micURL: micURL,
            sysURL: sysURL,
            timing: timing,
            model: model,
            language: config.language,
            speakers: Self.speakerOptions(from: config),
            onMicProgress: onMicProgress,
            onSysProgress: onSysProgress,
            onSeparatingSpeakers: { Task { @MainActor in run.isSeparatingSpeakers = true } }
        )
        let task = Task.detached(priority: .userInitiated) { () -> [LabeledSegment] in
            try Task.checkCancellation()
            if hasMic || hasSys {
                return try await CloudTranscriptionCoordinator.runDual(dualCfg)
            }
            guard hasMixed else { return [] }
            return try await CloudTranscriptionCoordinator.runMixed(
                backend: backend,
                audioURL: mixedURL,
                model: model,
                language: config.language,
                onProgress: onMicProgress
            )
        }
        defer { run.end() }

        let appSegments: [LabeledSegment]
        do {
            appSegments = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch {
            // URLSession reports a cancelled upload as `URLError.cancelled`.
            // Callers tell a cancel from a failure by `CancellationError`.
            if Task.isCancelled { throw CancellationError() }
            throw error
        }

        run.liveSegments = appSegments.map(Self.toLiveSegment)
        armIdleTimer(minutes: config.idleUnloadMinutes)
        return TranscriptFormatter.formatDual(appSegments)
    }
}
