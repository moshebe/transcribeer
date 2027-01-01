import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "MicSpeakerLabels")

// MARK: - Speaker labels for a two-source session

/// One set of labelling rules for every backend that returns segment times
/// (WhisperKit, TinyASR, SpeechAnalyzer and the cloud backends).
///
/// Rules for the microphone segments. A call is a session with speech on
/// the system audio; a room is one without.
/// - Call: `selfLabel`. With `diarizeMic` on and two or more real voices at
///   the microphone (`isSingleVoice`), the diarizer's labels (`Speaker 0`, …).
/// - Room: `neutralLabel`. With `diarizeMic` on, the diarizer's labels,
///   also for one voice: the user may not be the one who speaks.
/// - A diarizer that fails or finds no speaker gives the labels of
///   `diarizeMic` off. The text always stays.
///
/// System audio segments always get `otherLabel`.
extension DualSourceTranscriber {
    /// Label for microphone speech when the app cannot tell who spoke.
    public static let neutralLabel = "Speaker"

    /// Runs speaker separation on one audio file. `numSpeakers` is `nil` for auto.
    public typealias Diarizer = (_ audioURL: URL, _ numSpeakers: Int?) async throws -> [DiarSegment]

    public struct SpeakerOptions: Sendable {
        public var selfLabel: String
        public var otherLabel: String
        /// Separate the voices on the microphone track (`diarize_mic_multiuser`).
        public var diarizeMic: Bool
        /// Expected number of speakers on the microphone; `nil` detects it.
        public var numSpeakers: Int?

        public init(selfLabel: String, otherLabel: String, diarizeMic: Bool, numSpeakers: Int? = nil) {
            self.selfLabel = selfLabel
            self.otherLabel = otherLabel
            self.diarizeMic = diarizeMic
            self.numSpeakers = numSpeakers
        }

        /// `numSpeakers` 0 or less means auto, as in `config.toml`.
        public init(audio: AppConfig.AudioSettings, numSpeakers: Int) {
            self.init(
                selfLabel: audio.selfLabel,
                otherLabel: audio.otherLabel,
                diarizeMic: audio.diarizeMicMultiuser,
                numSpeakers: numSpeakers > 0 ? numSpeakers : nil
            )
        }
    }

    /// Label the microphone and system segments, move them onto one timeline
    /// and interleave them by start time.
    ///
    /// Segment times must be relative to their own file. A diarization error
    /// never throws: the transcript may have cost money, so the text stays.
    /// Only a cancellation throws.
    ///
    /// - Parameters:
    ///   - diarize: `nil` uses `diarizeFunc`.
    ///   - onSeparationStage: told when the mic speaker separation waits for
    ///     the recording, waits for its turn or runs (`DiarizationGate`).
    public static func labelAndMerge(
        micSegments: [TranscriptSegment]?,
        sysSegments: [TranscriptSegment]?,
        micURL: URL?,
        timing: TimingInfo,
        options: SpeakerOptions,
        diarize: Diarizer? = nil,
        onSeparationStage: (@Sendable (DiarizationGate.Stage) -> Void)? = nil
    ) async throws -> [LabeledSegment] {
        let (micOffset, sysOffset) = streamOffsets(timing)
        let sysHasSpeech = !(sysSegments ?? []).isEmpty
        let mic = try await labelMic(
            micSegments ?? [],
            micURL: micURL,
            sysHasSpeech: sysHasSpeech,
            options: options,
            diarize: diarize,
            onSeparationStage: onSeparationStage
        )
        let micShifted = mic.map { seg in
            LabeledSegment(start: seg.start + micOffset, end: seg.end + micOffset, speaker: seg.speaker, text: seg.text)
        }
        let sys = (sysSegments ?? []).map { seg in
            LabeledSegment(
                start: seg.start + sysOffset,
                end: seg.end + sysOffset,
                speaker: options.otherLabel,
                text: seg.text
            )
        }
        // Stable interleave: earlier start wins; on ties, the microphone comes first.
        return (micShifted + sys).sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.speaker != options.otherLabel && b.speaker == options.otherLabel
        }
    }

    /// Largest share of the microphone speech time that all voices other than
    /// the main one may hold together, and the microphone still counts as one
    /// voice. The diarizer makes small clusters from noise, echo and coughs: in
    /// a real 58-minute room recording, the 7 smallest of 9 clusters held 8% of
    /// the speech together. At 10%, a second person who speaks more than about
    /// 1 minute in each 10 minutes of speech counts as a real voice.
    static let singleVoiceMaxRestShare = 0.10

    /// Microphone segments with their speaker label, times not shifted.
    static func labelMic(
        _ segments: [TranscriptSegment],
        micURL: URL?,
        sysHasSpeech: Bool,
        options: SpeakerOptions,
        diarize: Diarizer?,
        onSeparationStage: (@Sendable (DiarizationGate.Stage) -> Void)? = nil
    ) async throws -> [LabeledSegment] {
        guard !segments.isEmpty else { return [] }

        if options.diarizeMic, let micURL {
            let diarSegments = try await DiarizationGate.$stageObserver.withValue(onSeparationStage) {
                try await diarizeMic(micURL, options: options, diarize: diarize ?? diarizeFunc)
            }
            // In a call, one voice at the microphone is the user.
            if let diarSegments, !(sysHasSpeech && isSingleVoice(diarSegments)) {
                return TranscriptFormatter.assignSpeakers(whisperSegments: segments, diarSegments: diarSegments)
            }
        }

        let label = sysHasSpeech ? options.selfLabel : neutralLabel
        return segments.map { labeled($0, label) }
    }

    /// `true` when one voice holds all but `singleVoiceMaxRestShare` of the speech time.
    static func isSingleVoice(_ diarSegments: [DiarSegment]) -> Bool {
        var seconds: [String: Double] = [:]
        for seg in diarSegments {
            seconds[seg.speaker, default: 0] += max(0, seg.end - seg.start)
        }
        let total = seconds.values.reduce(0, +)
        guard total > 0, let main = seconds.values.max() else { return true }
        return (total - main) / total <= singleVoiceMaxRestShare
    }

    /// The diarizer's segments, or `nil` when it fails or finds no speaker.
    /// Then the caller labels as with diarization off; only the log says so.
    private static func diarizeMic(
        _ micURL: URL,
        options: SpeakerOptions,
        diarize: Diarizer
    ) async throws -> [DiarSegment]? {
        let diarSegments: [DiarSegment]
        do {
            diarSegments = try await diarize(micURL, options.numSpeakers)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            logger.error(
                "mic diarization failed, speakers not separated: \(error.localizedDescription, privacy: .private)"
            )
            return nil
        }
        guard !diarSegments.isEmpty else {
            logger.warning("mic diarization found no speaker, speakers not separated")
            return nil
        }
        let speakers = Set(diarSegments.map(\.speaker)).count
        logger.info(
            """
            mic diarization segments=\(diarSegments.count, privacy: .public) \
            speakers=\(speakers, privacy: .public) singleVoice=\(isSingleVoice(diarSegments), privacy: .public)
            """
        )
        return diarSegments
    }

    private static func labeled(_ seg: TranscriptSegment, _ speaker: String) -> LabeledSegment {
        LabeledSegment(start: seg.start, end: seg.end, speaker: speaker, text: seg.text)
    }
}
