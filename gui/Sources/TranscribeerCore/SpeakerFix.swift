import Foundation
import os
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "SpeakerFix")

/// "Fix Speakers": label the speakers of a saved transcript again, on this
/// Mac, with no new transcription.
///
/// - With `segments.json` whose words still match `transcript.txt`, the
///   segments are labelled again exactly as a new transcription would label
///   them (`DualSourceTranscriber.label`).
/// - Otherwise (an older transcript), the microphone lines of `transcript.txt`
///   are split where the voice changes: the diarizer runs on the microphone
///   audio, the words of each line are spread over its speech time, and each
///   word gets the voice that speaks then. Lines of the other side ("Them")
///   stay. A few words near a change can go to the wrong person.
///
/// The voices are always separated: the user asked for it. The other rules
/// (a call with one voice at the microphone stays "You") are the same as for
/// a new transcription. A failed separation throws, so nothing changes.
public enum SpeakerFix {
    /// How the fix works on one session.
    public enum Plan: Equatable, Sendable {
        /// Label `segments.json` again.
        case segments(SessionSegments)
        /// Split the saved lines where the voice changes.
        case lines([TranscriptLine])
    }

    /// Why a session can't be fixed. The text is for the menu item's help.
    public enum Unavailable: LocalizedError, Equatable, Sendable {
        case noTranscript
        case noMicAudio
        case notMappable
        case noMicLines
        case otherSideUnknown

        public var reason: String {
            switch self {
            case .noTranscript: "There is no transcript to fix."
            case .noMicAudio: "This session has no separate microphone recording to listen to."
            case .notMappable:
                "The transcript was changed outside the app, and its lines no longer have times that can be matched "
                    + "to the recording."
            case .noMicLines: "No line of this transcript comes from the microphone."
            case .otherSideUnknown:
                "This older transcript does not say which lines come from the other side of the call."
            }
        }

        public var errorDescription: String? { reason }
    }

    public enum FixError: LocalizedError, Equatable {
        case noVoices

        public var errorDescription: String? {
            switch self {
            case .noVoices:
                "Speaker separation found no voices on the microphone recording. The transcript is unchanged."
            }
        }
    }

    /// Fewest words a piece of a split line keeps. A shorter piece joins the
    /// piece before it (or after it, at the start of a line): a voice change
    /// for one or two words is more often a wrong guess than a real reply.
    static let minPieceWords = 3

    // MARK: - Plan

    /// The plan for a session, or why it can't be fixed.
    ///
    /// - Parameters:
    ///   - transcript: `transcript.txt`.
    ///   - segments: `segments.json`, if the session has one.
    ///   - hasMicAudio: the session has a microphone file.
    ///   - selfLabel: the label of the microphone in Settings now.
    public static func plan(
        transcript: String,
        segments: SessionSegments?,
        hasMicAudio: Bool,
        selfLabel: String
    ) -> Result<Plan, Unavailable> {
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.noTranscript)
        }
        guard hasMicAudio else { return .failure(.noMicAudio) }
        if let segments, segments.segments.contains(where: { $0.source == .mic }),
           words(of: segments.segments.map(\.text)) == words(of: TranscriptParser.parse(transcript).map(\.text)) {
            return .success(.segments(segments))
        }
        guard let lines = mappableLines(transcript) else { return .failure(.notMappable) }
        guard lines.contains(where: { isMicLabel($0.speaker, selfLabel: selfLabel) }) else {
            return .failure(.noMicLines)
        }
        return .success(.lines(lines))
    }

    /// Whether a line with `label` comes from the microphone: the user's label
    /// now, the default one, or a label of the speaker separation. Any other
    /// label stays as it is. The label of the other side can differ from the
    /// one in Settings now, when the user changed it after the transcription.
    static func isMicLabel(_ label: String, selfLabel: String) -> Bool {
        label == selfLabel || label == "You" || isSeparated(label)
    }

    private static func isSeparated(_ label: String) -> Bool {
        label == DualSourceTranscriber.neutralLabel || label.hasPrefix(DualSourceTranscriber.neutralLabel + " ")
    }

    /// Whether an older transcript has only separated voices ("Speaker 1",
    /// "Speaker 2"). Some of them can be from the other side of a call, so
    /// the caller checks that the system audio has no sound before a fix.
    public static func needsSilentOtherSide(_ plan: Plan) -> Bool {
        guard case let .lines(lines) = plan else { return false }
        return lines.allSatisfy { isSeparated($0.speaker) }
    }

    /// The parsed lines when every line of the file has the
    /// `[MM:SS -> MM:SS] Speaker: text` form and the starts never go back.
    static func mappableLines(_ transcript: String) -> [TranscriptLine]? {
        let raw = transcript.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
        // The parser joins a line without a time to the one before it.
        guard !raw.isEmpty, raw.allSatisfy(isHeader) else { return nil }
        let lines = TranscriptParser.parse(transcript)
        for (prev, next) in zip(lines, lines.dropFirst()) where next.start < prev.start {
            return nil
        }
        return lines.isEmpty ? nil : lines
    }

    private static let headerPattern = try? NSRegularExpression(
        pattern: #"^\s*\[\d+(?::\d{2}){1,2} -> \d+(?::\d{2}){1,2}\]\s+[^:]+?:"#
    )

    private static func isHeader(_ line: String) -> Bool {
        headerPattern?.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)) != nil
    }

    private static func words(of texts: [String]) -> [Substring] {
        texts.flatMap { TranscriptParser.sanitize($0).split(whereSeparator: \.isWhitespace) }
    }

    // MARK: - Run

    /// Label the session again. Throws `FixError.noVoices` when the diarizer
    /// finds nobody, a diarizer error as it is, and `CancellationError`.
    ///
    /// - Parameters:
    ///   - micOffset: start of the microphone file on the session timeline.
    ///   - options: the current labels; `diarizeMic` is ignored (always on).
    public static func run(
        _ plan: Plan,
        micURL: URL,
        micOffset: Double,
        options: DualSourceTranscriber.SpeakerOptions,
        diarize: @escaping DualSourceTranscriber.Diarizer
    ) async throws -> [LabeledSegment] {
        let voices = try await diarize(micURL, options.numSpeakers)
        try Task.checkCancellation()
        guard voices.contains(where: { $0.end > $0.start }) else { throw FixError.noVoices }
        logger.info(
            """
            speaker fix voices=\(Set(voices.map(\.speaker)).count, privacy: .public) \
            segments=\(voices.count, privacy: .public)
            """
        )
        var separating = options
        separating.diarizeMic = true

        switch plan {
        case let .segments(file):
            return try await DualSourceTranscriber.label(
                file.segments,
                micURL: micURL,
                micOffset: micOffset,
                options: separating,
                diarize: { _, _ in voices }
            )
        case let .lines(lines):
            let timeline = voices.map { DualSourceTranscriber.shifted($0, by: micOffset) }
            return relabel(lines: lines, voices: timeline, options: separating)
        }
    }

    /// The lines split at voice changes and labelled with the rules of
    /// `DualSourceTranscriber.labelMic`. `voices` are on the timeline.
    static func relabel(
        lines: [TranscriptLine],
        voices: [DiarSegment],
        options: DualSourceTranscriber.SpeakerOptions
    ) -> [LabeledSegment] {
        let hasOtherSide = lines.contains { !isMicLabel($0.speaker, selfLabel: options.selfLabel) }
        // In a call, one voice at the microphone is the user.
        let keepSelf = hasOtherSide && DualSourceTranscriber.isSingleVoice(voices)
        let sorted = voices.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var out: [LabeledSegment] = []
        for line in lines {
            if !isMicLabel(line.speaker, selfLabel: options.selfLabel) {
                out.append(LabeledSegment(
                    start: line.start, end: line.end, speaker: line.speaker, text: line.text, source: .sys
                ))
            } else if keepSelf {
                out.append(LabeledSegment(
                    start: line.start, end: line.end, speaker: options.selfLabel, text: line.text, source: .mic
                ))
            } else {
                out += split(line, voices: sorted)
            }
        }
        return out
    }

    // MARK: - Split one line

    /// One word with its place in the line's speech time.
    private struct Word {
        let text: Substring
        let speaker: String
        let start: Double
        let end: Double
    }

    /// `line` cut into pieces where the voice changes. The words are spread
    /// over the speech time of the line in proportion to their length.
    static func split(_ line: TranscriptLine, voices: [DiarSegment]) -> [LabeledSegment] {
        let tokens = line.text.split(whereSeparator: \.isWhitespace)
        // `transcript.txt` keeps whole seconds: a line can end in the second it starts.
        let window = (start: line.start, end: max(line.end, line.start + 1))
        let speech = speechTime(in: window, voices: voices)
        let total = speech.reduce(0) { $0 + $1.end - $1.start }
        guard !tokens.isEmpty, total > 0 else {
            let speaker = nearestSpeaker(to: (window.start + window.end) / 2, voices: voices) ?? line.speaker
            return [piece(line, speaker: speaker, start: line.start, end: line.end, text: line.text)]
        }

        let chars = Double(tokens.reduce(0) { $0 + $1.count + 1 })
        var used = 0.0
        let words = tokens.map { token -> Word in
            let from = used / chars * total
            used += Double(token.count + 1)
            let to = used / chars * total
            // The middle of the word decides its voice.
            let speaker = point(at: (from + to) / 2, in: speech).speaker
            return Word(
                text: token,
                speaker: speaker,
                start: point(at: from, in: speech).time,
                end: point(at: to, in: speech).time
            )
        }
        return merged(runs(of: words)).map { run in
            piece(
                line,
                speaker: run[0].speaker,
                start: run[0].start,
                end: run[run.count - 1].end,
                text: run.map(\.text).joined(separator: " ")
            )
        }
    }

    private static func piece(
        _ line: TranscriptLine, speaker: String, start: Double, end: Double, text: String
    ) -> LabeledSegment {
        LabeledSegment(start: start, end: max(start, end), speaker: speaker, text: text, source: .mic)
    }

    /// Consecutive words of one voice.
    private static func runs(of words: [Word]) -> [[Word]] {
        var runs: [[Word]] = []
        for word in words {
            if let last = runs.last?.last, last.speaker == word.speaker {
                runs[runs.count - 1].append(word)
            } else {
                runs.append([word])
            }
        }
        return runs
    }

    /// Runs shorter than `minPieceWords` joined to a neighbor, then runs of
    /// one voice that now touch joined together.
    private static func merged(_ runs: [[Word]]) -> [[Word]] {
        guard runs.count > 1 else { return runs }
        var out: [[Word]] = []
        var pending: [Word] = []
        for run in runs {
            let words = pending + run
            pending = []
            if words.count < minPieceWords {
                if out.isEmpty {
                    pending = words
                } else {
                    out[out.count - 1] += relabelled(words, as: out[out.count - 1][0].speaker)
                }
            } else if let last = out.last?.first, last.speaker == words[words.count - 1].speaker {
                out[out.count - 1] += relabelled(words, as: last.speaker)
            } else {
                out.append(relabelled(words, as: words[words.count - 1].speaker))
            }
        }
        if !pending.isEmpty {
            if out.isEmpty {
                out.append(pending)
            } else {
                out[out.count - 1] += relabelled(pending, as: out[out.count - 1][0].speaker)
            }
        }
        return out
    }

    private static func relabelled(_ words: [Word], as speaker: String) -> [Word] {
        words.map { Word(text: $0.text, speaker: speaker, start: $0.start, end: $0.end) }
    }

    /// The parts of `window` where a voice speaks, in order, each with its
    /// voice. Where two voices overlap, the one that started first keeps
    /// the time.
    private static func speechTime(
        in window: (start: Double, end: Double),
        voices: [DiarSegment]
    ) -> [DiarSegment] {
        var out: [DiarSegment] = []
        var covered = window.start
        for voice in voices where voice.end > window.start && voice.start < window.end {
            let start = max(voice.start, covered, window.start)
            let end = min(voice.end, window.end)
            guard end > start else { continue }
            out.append(DiarSegment(start: start, end: end, speaker: voice.speaker))
            covered = end
        }
        return out
    }

    /// The voice and timeline time at `offset` seconds into `speech`.
    private static func point(at offset: Double, in speech: [DiarSegment]) -> (speaker: String, time: Double) {
        var left = offset
        for part in speech {
            let length = part.end - part.start
            if left < length { return (part.speaker, part.start + left) }
            left -= length
        }
        let last = speech[speech.count - 1]
        return (last.speaker, last.end)
    }

    private static func nearestSpeaker(to time: Double, voices: [DiarSegment]) -> String? {
        voices.min { distance($0, time) < distance($1, time) }?.speaker
    }

    private static func distance(_ voice: DiarSegment, _ time: Double) -> Double {
        if voice.start <= time, time <= voice.end { return 0 }
        return time < voice.start ? voice.start - time : time - voice.end
    }
}
