import Foundation

/// Removes the two known Whisper failure modes from a transcript: decoder
/// loops (one sentence repeated many times) and stock phrases the model
/// invents over silence.
///
/// The filter runs on the segments of ONE audio source (mic, sys or the mixed
/// file), before speakers are merged. Real speech from the other side of the
/// call then cannot hide a loop, and a loop on one side cannot eat the other.
///
/// Every rule keeps real repeated speech: a loop is cut back to its first
/// occurrence, never removed fully, and short units ("yes", "כן", "okay")
/// need many more repeats than full sentences.
///
/// Pure and deterministic, so the rules are pinned by tests without audio.
public enum HallucinationFilter {
    // MARK: - Rules

    /// Thresholds and phrase lists. Injectable so tests and callers can tune them.
    public struct Rules: Sendable {
        /// A unit of this many words or fewer counts as "short" (yes, okay, thank you).
        public var shortUnitMaxWords = 2
        /// Back-to-back repeats a short unit needs before it is a loop.
        /// "Yes, yes" and "no no no no" stay; Whisper loops run far longer.
        public var shortUnitMinRepeats = 8
        /// Back-to-back repeats a unit of three or more words needs before it is a loop.
        public var longUnitMinRepeats = 4
        /// Repeats of a unit of three or more words that make a loop at any spacing.
        /// Catches loops across decoding windows over a long pause.
        public var longUnitAnySpacingRepeats = 10
        /// Largest pause (seconds) between two segments that still counts as back-to-back.
        public var maxLoopGap: Double = 2.0
        /// Longest unit (words) the in-segment loop search looks for.
        public var maxInnerUnitWords = 20
        /// No-speech probability at or above which a stock silence phrase is dropped.
        /// Same value as Whisper's own `noSpeechThreshold`.
        public var noSpeechThreshold: Double = 0.6
        /// Lines nobody says in a meeting: subtitle credits from Whisper's
        /// training data. A segment that is only one of these is dropped.
        /// Matching ignores case, punctuation and diacritics.
        public var creditLines = Self.defaultCreditLines
        /// Phrases people DO say, but which Whisper also invents over silence.
        /// Dropped only when the backend also reports no speech for the segment.
        public var silencePhrases = Self.defaultSilencePhrases

        public init() {}

        public static let defaultCreditLines = [
            "Subtitles by the Amara.org community",
            "Transcription by CastingWords",
            // The ivrit.ai models learned this from Knesset recordings.
            "תודה רבה אדוני יושב ראש הכנסת",
        ]

        public static let defaultSilencePhrases = [
            "Thank you.",
            "Thank you very much.",
            "Thanks for watching!",
            "Thank you for watching.",
            "Bye.",
            "You",
            "תודה.",
            "תודה רבה.",
            "תודה שצפיתם.",
        ]

        public static let standard = Self()

        func minRepeats(forUnitWords words: Int) -> Int {
            words <= shortUnitMaxWords ? shortUnitMinRepeats : longUnitMinRepeats
        }
    }

    // MARK: - Result

    /// What the filter changed. Counts only: no transcript text, so it is safe to log.
    public struct Report: Sendable, Equatable {
        /// Segments removed because they repeated the segment before them.
        public var loopSegmentsRemoved = 0
        /// Segments whose text held an in-segment loop that was cut back.
        public var segmentsTrimmed = 0
        /// Segments removed because they were a credit line or a silence phrase.
        public var phraseSegmentsRemoved = 0

        public var segmentsRemoved: Int { loopSegmentsRemoved + phraseSegmentsRemoved }
        public var isEmpty: Bool { segmentsRemoved == 0 && segmentsTrimmed == 0 }

        public init(loopSegmentsRemoved: Int = 0, segmentsTrimmed: Int = 0, phraseSegmentsRemoved: Int = 0) {
            self.loopSegmentsRemoved = loopSegmentsRemoved
            self.segmentsTrimmed = segmentsTrimmed
            self.phraseSegmentsRemoved = phraseSegmentsRemoved
        }
    }

    public struct Output: Sendable {
        public let segments: [TranscriptSegment]
        public let report: Report
    }

    // MARK: - Apply

    /// Filter the segments of one source. Order is kept; segments are not re-sorted.
    public static func apply(_ segments: [TranscriptSegment], rules: Rules = .standard) -> Output {
        var report = Report()
        let phrases = PhraseSets(rules: rules)

        let kept = segments.filter { !isStockPhrase($0, phrases: phrases, rules: rules) }
        report.phraseSegmentsRemoved = segments.count - kept.count

        let trimmed = kept.map { seg -> TranscriptSegment in
            guard let text = collapseInnerLoops(seg.text, rules: rules) else { return seg }
            report.segmentsTrimmed += 1
            return TranscriptSegment(start: seg.start, end: seg.end, text: text, noSpeechProb: seg.noSpeechProb)
        }

        let collapsed = collapseSegmentLoops(trimmed, rules: rules)
        report.loopSegmentsRemoved = trimmed.count - collapsed.count
        return Output(segments: collapsed, report: report)
    }

    // MARK: - Stock phrases

    /// The phrase lists, normalized once per `apply` call.
    struct PhraseSets {
        let credit: Set<String>
        let silence: Set<String>

        init(rules: Rules) {
            credit = Set(rules.creditLines.map(HallucinationFilter.normalize))
            silence = Set(rules.silencePhrases.map(HallucinationFilter.normalize))
        }
    }

    static func isStockPhrase(_ seg: TranscriptSegment, phrases: PhraseSets, rules: Rules) -> Bool {
        let key = normalize(seg.text)
        if phrases.credit.contains(key) { return true }
        guard phrases.silence.contains(key), let noSpeech = seg.noSpeechProb else { return false }
        return noSpeech >= rules.noSpeechThreshold
    }

    // MARK: - Loops across segments

    /// Cut each run of identical consecutive segments back to its first segment
    /// when the run is a loop. See `Rules` for when a run is a loop.
    static func collapseSegmentLoops(_ segments: [TranscriptSegment], rules: Rules) -> [TranscriptSegment] {
        let keys = segments.map { normalize($0.text) }
        var result: [TranscriptSegment] = []
        var start = 0
        while start < segments.count {
            var end = start + 1
            while end < segments.count, !keys[start].isEmpty, keys[end] == keys[start] {
                end += 1
            }
            let words = keys[start].split(separator: " ").count
            result += collapseRun(Array(segments[start..<end]), unitWords: words, rules: rules)
            start = end
        }
        return result
    }

    private static func collapseRun(
        _ run: [TranscriptSegment],
        unitWords: Int,
        rules: Rules
    ) -> [TranscriptSegment] {
        guard let first = run.first, run.count > 1 else { return run }
        if unitWords > rules.shortUnitMaxWords, run.count >= rules.longUnitAnySpacingRepeats {
            return [first]
        }
        // Split into back-to-back groups; only a long enough group is a loop.
        var result: [TranscriptSegment] = []
        var group: [TranscriptSegment] = []
        let minRepeats = rules.minRepeats(forUnitWords: unitWords)
        func flush() {
            guard let head = group.first else { return }
            result += group.count >= minRepeats ? [head] : group
            group = []
        }
        for seg in run {
            if let last = group.last, seg.start - last.end > rules.maxLoopGap {
                flush()
            }
            group.append(seg)
        }
        flush()
        return result
    }

    // MARK: - Loops inside one segment

    /// The text with every in-segment loop cut back to one copy, or `nil`
    /// when the text has no loop. Words keep their original spelling and
    /// punctuation; matching ignores case and punctuation.
    static func collapseInnerLoops(_ text: String, rules: Rules) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let keys = words.map(normalize)
        var result: [String] = []
        var index = 0
        var changed = false
        while index < words.count {
            if let loop = longestLoop(in: keys, at: index, rules: rules) {
                result += words[index..<(index + loop.unit)]
                index += loop.unit * loop.repeats
                changed = true
            } else {
                result.append(words[index])
                index += 1
            }
        }
        return changed ? result.joined(separator: " ") : nil
    }

    /// The loop starting at `index` that covers the most words, if any.
    /// On a tie the shorter unit wins.
    private static func longestLoop(
        in keys: [String],
        at index: Int,
        rules: Rules
    ) -> (unit: Int, repeats: Int)? {
        let remaining = keys.count - index
        guard remaining >= 2, !keys[index].isEmpty else { return nil }
        var best: (unit: Int, repeats: Int)?
        for unit in 1...min(rules.maxInnerUnitWords, remaining / 2) {
            let pattern = keys[index..<(index + unit)]
            var repeats = 1
            while index + (repeats + 1) * unit <= keys.count,
                  keys[(index + repeats * unit)..<(index + (repeats + 1) * unit)] == pattern {
                repeats += 1
            }
            guard repeats >= rules.minRepeats(forUnitWords: unit) else { continue }
            if unit * repeats > (best.map { $0.unit * $0.repeats } ?? 0) {
                best = (unit, repeats)
            }
        }
        return best
    }

    // MARK: - Normalization

    /// Lowercase, strip Whisper special tokens, diacritics (Hebrew niqqud),
    /// punctuation and symbols, and collapse whitespace.
    static func normalize(_ text: String) -> String {
        let noTokens = text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: " ", options: .regularExpression)
        let folded = noTokens
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // `alphanumerics` includes combining marks, and the folding above keeps
        // Hebrew points, so drop marks (`nonBaseCharacters`) explicitly.
        let scalars = folded.unicodeScalars.filter { scalar in
            if CharacterSet.nonBaseCharacters.contains(scalar) { return false }
            return CharacterSet.alphanumerics.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
