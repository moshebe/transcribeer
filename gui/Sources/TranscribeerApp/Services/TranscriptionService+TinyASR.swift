import Foundation
import TranscribeerCore

// MARK: - TinyASR (local)

@MainActor
extension TranscriptionService {
    func transcribeTinyASR(
        session: URL,
        config: AppConfig,
        timing: DualSourceTranscriber.TimingInfo,
        run: TranscriptionRun,
    ) async throws -> String {
        disarmIdleTimer()
        run.begin()

        defer {
            run.end()
            modelLoadActivity = nil
            // A WhisperKit model from an earlier run can still be in memory.
            armIdleTimer(minutes: config.idleUnloadMinutes)
        }

        let callbacks = TinyASRTranscriber.Progress(
            onDownload: { fraction in
                Task { @MainActor in self.applyTinyASRDownload(fraction) }
            },
            onMic: { value in
                Task { @MainActor in self.applyMicProgress(value, to: run) }
            },
            onSys: { value in
                Task { @MainActor in self.applySysProgress(value, to: run) }
            },
            onSeparatingSpeakers: { Task { @MainActor in run.isSeparatingSpeakers = true } }
        )
        let options = TinyASRTranscriber.Options(
            language: config.language,
            speakers: Self.speakerOptions(from: config),
            context: Self.tinyASRContext(for: session)
        )

        let output = try await TinyASRTranscriber.transcribe(
            session: session,
            options: options,
            timing: timing,
            progress: callbacks
        )

        if config.language == "auto", let detected = output.detectedLanguage, !detected.isEmpty {
            run.detectedLanguage = detected
        }
        run.liveSegments = output.segments.map(Self.toLiveSegment)
        return TranscriptFormatter.formatDual(output.segments)
    }

    /// The meeting title and the participant names make the recognizer prefer
    /// those spellings. Both are empty for a recording with no meeting data.
    static func tinyASRContext(for session: URL) -> TinyASRContext {
        let meeting = SummaryContext.meeting(in: session)
        let names = meeting.participants.map(\.name).filter { !$0.isEmpty }
        return TinyASRContext(
            title: meeting.title.trimmingCharacters(in: .whitespacesAndNewlines),
            description: names.joined(separator: ", ")
        )
    }

    /// A download is done at 1.0; the files load in well under a second, so
    /// the notice goes away instead of changing to "loading".
    private func applyTinyASRDownload(_ fraction: Double) {
        guard fraction < 1 else {
            modelLoadActivity = nil
            return
        }
        let rounded = (fraction * 100).rounded(.down) / 100
        let next = ModelLoadActivity(modelName: "TinyASR", phase: .downloading(fraction: rounded))
        if modelLoadActivity != next { modelLoadActivity = next }
    }
}
