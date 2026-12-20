import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "DualSourceTranscriber")

/// Transcribes dual-source (mic + system audio) sessions or falls back to
/// legacy single-file transcription.
///
/// The dual path runs `ChunkedTranscriber` in parallel on both CAFs, offsets
/// timestamps into a common timeline using `TimingInfo`, tags mic segments as
/// "self" and sys segments as "other", then interleaves by start time.
///
/// The legacy path transcribes `audio.m4a` and optionally runs diarization.
public enum DualSourceTranscriber {
    /// Wall-clock anchors for aligning the two streams.
    public struct TimingInfo: Sendable {
        public let micStartEpoch: Double?
        public let sysStartEpoch: Double?

        public init(micStartEpoch: Double?, sysStartEpoch: Double?) {
            self.micStartEpoch = micStartEpoch
            self.sysStartEpoch = sysStartEpoch
        }
    }

    // MARK: - Public API

    /// Result of a dual-source transcription: the merged labeled segments plus
    /// the language WhisperKit auto-detected. `detectedLanguage` is `nil` when
    /// an explicit language code was used instead of `"auto"`.
    public struct TranscriptionOutput: Sendable {
        public let segments: [LabeledSegment]
        /// Two-letter ISO 639-1 code detected by WhisperKit during auto-detection.
        /// `nil` when an explicit language code was provided.
        public let detectedLanguage: String?

        public init(segments: [LabeledSegment], detectedLanguage: String?) {
            self.segments = segments
            self.detectedLanguage = detectedLanguage
        }
    }

    /// Transcribe a session directory.
    ///
    /// - If a per-source sidecar (`audio.mic.*`/`audio.sys.*`, raw CAF or
    ///   compressed M4A) exists, runs the dual path.
    /// - Otherwise falls back to `audio.m4a` legacy transcription.
    public static func transcribe(
        session: URL,
        cfg: AppConfig,
        timing: TimingInfo,
        budget: TranscriptionBudget = .conservative,
        onMicProgress: (@Sendable (Double) -> Void)? = nil,
        onSysProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> TranscriptionOutput {
        let micURL = SourceAudioFiles.preferredURL(in: session, source: .mic)
        let sysURL = SourceAudioFiles.preferredURL(in: session, source: .sys)

        if micURL != nil || sysURL != nil {
            return try await transcribeDual(
                mic: micURL,
                sys: sysURL,
                timing: timing,
                cfg: cfg,
                budget: budget,
                progress: .init(mic: onMicProgress, sys: onSysProgress)
            )
        }

        let mixedURL = session.appendingPathComponent("audio.m4a")
        return try await transcribeLegacyMixed(
            mixed: mixedURL,
            cfg: cfg,
            budget: budget,
            onProgress: onMicProgress
        )
    }

    // MARK: - Test seams

    /// Swappable diarization backend for unit testing.
    internal static var diarizeFunc: (
        _ audioURL: URL,
        _ numSpeakers: Int?
    ) async throws -> [DiarSegment] = { audioURL, numSpeakers in
        try await DiarizationService.diarize(audioURL: audioURL, numSpeakers: numSpeakers)
    }

    /// Swappable chunk transcription backend for unit testing.
    /// Returns the full `ChunkedTranscriber.TranscriptionOutput` so the dual
    /// path can propagate WhisperKit's detected language alongside segments.
    internal static var transcribeChunkFunc: (
        _ audioURL: URL,
        _ modelName: String,
        _ modelRepo: String?,
        _ downloadBase: URL,
        _ language: String,
        _ budget: TranscriptionBudget,
        _ onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> ChunkedTranscriber.TranscriptionOutput = defaultTranscribeChunk

    // swiftlint:disable:next function_parameter_count
    private static func defaultTranscribeChunk(
        audioURL: URL,
        modelName: String,
        modelRepo: String?,
        downloadBase: URL,
        language: String,
        budget: TranscriptionBudget,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> ChunkedTranscriber.TranscriptionOutput {
        try await ChunkedTranscriber.transcribe(
            audioURL: audioURL,
            modelName: modelName,
            modelRepo: modelRepo,
            downloadBase: downloadBase,
            language: language,
            budget: budget,
            onProgress: onProgress
        )
    }

    /// Swappable audio-validation backend for unit testing.
    internal static var ensureAudibleFunc: (_ url: URL) throws -> Void = { url in
        try AudioValidation.ensureAudibleSignal(at: url)
    }

    // MARK: - Dual source

    internal struct ProgressCallbacks: Sendable {
        let mic: (@Sendable (Double) -> Void)?
        let sys: (@Sendable (Double) -> Void)?
    }

    internal static func transcribeDual(
        mic: URL?,
        sys: URL?,
        timing: TimingInfo,
        cfg: AppConfig,
        budget: TranscriptionBudget = .conservative,
        progress: ProgressCallbacks
    ) async throws -> TranscriptionOutput {
        if timing.micStartEpoch == nil && timing.sysStartEpoch == nil {
            logger.warning("timing.json missing; assuming both streams start at epoch 0")
        }

        let modelRepo = cfg.whisperModelRepo.isEmpty ? nil : cfg.whisperModelRepo
        let modelsDir = AppConfig.modelsDir

        // Silent-one-side handling: if a source is present on disk but has no
        // audible signal (e.g. mic denied, user muted, other participant
        // didn't speak), skip just that source instead of failing the whole
        // transcription. Without this, a common "one participant quiet" case
        // would hard-fail the pipeline.
        async let micTask: ChunkedTranscriber.TranscriptionOutput? = {
            guard let mic else { return nil }
            try Task.checkCancellation()
            do {
                try ensureAudibleFunc(mic)
            } catch {
                logger.info("mic audio silent, skipping: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            return try await transcribeChunkFunc(
                mic,
                cfg.whisperModel,
                modelRepo,
                modelsDir,
                cfg.language,
                budget,
                progress.mic
            )
        }()

        async let sysTask: ChunkedTranscriber.TranscriptionOutput? = {
            guard let sys else { return nil }
            try Task.checkCancellation()
            do {
                try ensureAudibleFunc(sys)
            } catch {
                logger.info("sys audio silent, skipping: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            return try await transcribeChunkFunc(
                sys,
                cfg.whisperModel,
                modelRepo,
                modelsDir,
                cfg.language,
                budget,
                progress.sys
            )
        }()

        let micOutput = try await micTask
        let sysOutput = try await sysTask
        let micSegments = micOutput.map { removeHallucinations($0.segments, source: "mic", audioURL: mic) }
        let sysSegments = sysOutput.map { removeHallucinations($0.segments, source: "sys", audioURL: sys) }
        let detectedLanguage = micOutput?.detectedLanguage ?? sysOutput?.detectedLanguage

        // Both sources came back empty — nothing to transcribe. Surface an
        // `.silent`-equivalent so the caller can treat it as a failed session.
        if (micSegments?.isEmpty ?? true) && (sysSegments?.isEmpty ?? true) {
            throw AudioValidationError.silent(
                url: mic ?? sys ?? URL(fileURLWithPath: "/"),
                probeSeconds: 0
            )
        }

        // Detected language flows from whichever source WhisperKit auto-detected
        // first (mic preferred); `nil` when an explicit language code was used.

        // Without mic diarization, offset + label + interleave is exactly what
        // the cloud path's `mergeAndTag` does — reuse it rather than duplicate.
        guard cfg.audio.diarizeMicMultiuser else {
            let segments = mergeAndTag(
                micSegments: micSegments,
                sysSegments: sysSegments,
                timing: timing,
                selfLabel: cfg.audio.selfLabel,
                otherLabel: cfg.audio.otherLabel
            )
            return TranscriptionOutput(segments: segments, detectedLanguage: detectedLanguage)
        }

        let (micOffset, sysOffset) = streamOffsets(timing)

        let micLabeled = try await diarizeAndLabelMic(
            micSegments: micSegments,
            micURL: mic,
            offset: micOffset,
            cfg: cfg
        )
        let sysLabeled = labelSysSegments(
            sysSegments: sysSegments,
            offset: sysOffset,
            otherLabel: cfg.audio.otherLabel
        )
        let segments = merge(mic: micLabeled, sys: sysLabeled, otherLabel: cfg.audio.otherLabel)
        return TranscriptionOutput(segments: segments, detectedLanguage: detectedLanguage)
    }

    private static func diarizeAndLabelMic(
        micSegments: [TranscriptSegment]?,
        micURL: URL?,
        offset: Double,
        cfg: AppConfig
    ) async throws -> [LabeledSegment] {
        guard let micSegments, let micURL else { return [] }

        let diarSegments = try await diarizeFunc(
            micURL,
            cfg.numSpeakers > 0 ? cfg.numSpeakers : nil
        )
        let assigned = TranscriptFormatter.assignSpeakers(
            whisperSegments: micSegments,
            diarSegments: diarSegments
        )
        return assigned.map { seg in
            LabeledSegment(
                start: seg.start + offset,
                end: seg.end + offset,
                speaker: seg.speaker,
                text: seg.text
            )
        }
    }

    private static func labelSysSegments(
        sysSegments: [TranscriptSegment]?,
        offset: Double,
        otherLabel: String
    ) -> [LabeledSegment] {
        guard let sysSegments else { return [] }
        return sysSegments.map { shifted($0, offset: offset, speaker: otherLabel) }
    }

    /// Apply a timeline offset and tag a whisper segment with a speaker label.
    private static func shifted(
        _ seg: TranscriptSegment,
        offset: Double,
        speaker: String
    ) -> LabeledSegment {
        LabeledSegment(
            start: seg.start + offset,
            end: seg.end + offset,
            speaker: speaker,
            text: seg.text
        )
    }

    private static func merge(
        mic: [LabeledSegment],
        sys: [LabeledSegment],
        otherLabel: String
    ) -> [LabeledSegment] {
        let labeled = mic + sys
        return labeled.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            let aIsMic = a.speaker != otherLabel
            let bIsMic = b.speaker != otherLabel
            return aIsMic && !bIsMic
        }
    }

    /// Pure logic: offset, tag, and interleave mic + sys segments.
    ///
    /// Public so the cloud transcription path in `TranscribeerApp` can
    /// reuse the same offset/labelling rules without re-implementing the
    /// timeline math, and so unit tests can call it without WhisperKit.
    public static func mergeAndTag(
        micSegments: [TranscriptSegment]?,
        sysSegments: [TranscriptSegment]?,
        timing: TimingInfo,
        selfLabel: String,
        otherLabel: String
    ) -> [LabeledSegment] {
        let (micOffset, sysOffset) = streamOffsets(timing)

        let mic = (micSegments ?? []).map { shifted($0, offset: micOffset, speaker: selfLabel) }
        let sys = (sysSegments ?? []).map { shifted($0, offset: sysOffset, speaker: otherLabel) }

        // Stable interleave: earlier start wins; on ties, mic (self) comes first.
        return (mic + sys).sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.speaker == selfLabel && b.speaker != selfLabel
        }
    }

    /// Per-stream offsets relative to the earliest *recorded* stream start.
    /// A missing epoch (stream absent) must not pull the session start to 0 —
    /// epochs are Unix timestamps, so that would shift the other stream by ~56 years.
    static func streamOffsets(_ timing: TimingInfo) -> (mic: Double, sys: Double) {
        let sessionStart = [timing.micStartEpoch, timing.sysStartEpoch].compactMap(\.self).min() ?? 0
        let mic = timing.micStartEpoch.map { $0 - sessionStart } ?? 0
        let sys = timing.sysStartEpoch.map { $0 - sessionStart } ?? 0
        return (mic, sys)
    }

    /// Run `HallucinationFilter` on one source and log what it removed.
    /// `audioURL` is that source's audio, read only if a segment needs a
    /// silence check. Segment times must be relative to that file.
    /// Logs counts only: AGENTS.md forbids transcript text in logs.
    public static func removeHallucinations(
        _ segments: [TranscriptSegment],
        source: String,
        audioURL: URL?
    ) -> [TranscriptSegment] {
        let output = HallucinationFilter.apply(segments, isSilent: AudioLevelMap.lazySilenceCheck(url: audioURL))
        let report = output.report
        if !report.isEmpty {
            logger.info(
                """
                hallucination filter source=\(source, privacy: .public) \
                in=\(segments.count, privacy: .public) \
                loopRemoved=\(report.loopSegmentsRemoved, privacy: .public) \
                phraseRemoved=\(report.phraseSegmentsRemoved, privacy: .public) \
                trimmed=\(report.segmentsTrimmed, privacy: .public)
                """
            )
        }
        return output.segments
    }

    // MARK: - Legacy mixed

    private static func transcribeLegacyMixed(
        mixed: URL,
        cfg: AppConfig,
        budget: TranscriptionBudget = .conservative,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> TranscriptionOutput {
        try ensureAudibleFunc(mixed)

        let chunkedOutput = try await transcribeChunkFunc(
            mixed,
            cfg.whisperModel,
            cfg.whisperModelRepo.isEmpty ? nil : cfg.whisperModelRepo,
            AppConfig.modelsDir,
            cfg.language,
            budget,
            onProgress
        )
        let segments = removeHallucinations(chunkedOutput.segments, source: "mixed", audioURL: mixed)

        let labeled: [LabeledSegment]
        if cfg.diarization == "off" || cfg.diarization == "none" {
            labeled = segments.map { seg in
                LabeledSegment(start: seg.start, end: seg.end, speaker: "Speaker", text: seg.text)
            }
        } else {
            let diarSegments = try await diarizeFunc(mixed, cfg.numSpeakers > 0 ? cfg.numSpeakers : nil)
            labeled = TranscriptFormatter.assignSpeakers(
                whisperSegments: segments,
                diarSegments: diarSegments
            )
        }

        return TranscriptionOutput(
            segments: labeled,
            detectedLanguage: chunkedOutput.detectedLanguage
        )
    }
}
