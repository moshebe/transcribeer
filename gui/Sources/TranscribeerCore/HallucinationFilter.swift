import Foundation

/// Removes the two known Whisper failure modes from a transcript: decoder
/// loops (one sentence repeated many times) and stock phrases the model
/// invents over silence.
///
/// The filter runs on the segments of ONE audio source (mic, sys or the mixed
/// file), before speakers are merged. Real speech from the other side of the
/// call then cannot hide a loop, and a loop on one side cannot eat the other.
///
/// Repetition alone never deletes text. A repeat or a stock phrase is removed
/// only with evidence that it is not speech:
/// - the source audio under the segment is silent (`isSilent`), or
/// - for loops only, the decoder marked the window as repetitive
///   (`compressionRatio` above `Rules.loopCompressionRatio`).
/// When the backend and the audio give no evidence, the text stays.
///
/// Pure and deterministic: the audio check is injected, so tests need no audio.
public enum HallucinationFilter {
    /// Tells whether the source audio under a segment is silent.
    /// Return `false` when unknown: no evidence means keep the text.
    public typealias SilenceCheck = (TranscriptSegment) -> Bool

    // MARK: - Rules

    /// Thresholds and phrase lists. Injectable so tests and callers can tune them.
    public struct Rules: Sendable {
        /// A unit of this many words or fewer counts as "short" (yes, okay, thank you).
        public var shortUnitMaxWords = 2
        /// Back-to-back repeats a short unit needs before it is a loop candidate.
        /// "Yes, yes" and "no no no no" stay; Whisper loops run far longer.
        public var shortUnitMinRepeats = 8
        /// Back-to-back repeats a unit of three or more words needs before it is a loop candidate.
        public var longUnitMinRepeats = 4
        /// Repeats of a unit of three or more words that make a loop candidate at any spacing.
        /// Catches loops across decoding windows over a long pause.
        public var longUnitAnySpacingRepeats = 10
        /// Largest pause (seconds) between two segments that still counts as back-to-back.
        public var maxLoopGap: Double = 2.0
        /// Longest unit (words) the in-segment loop search looks for.
        public var maxInnerUnitWords = 20
        /// Decoder compression ratio above which a window counts as repetitive.
        /// Same value as Whisper's `compressionRatioThreshold`.
        public var loopCompressionRatio: Double = 2.4
        /// Lines nobody says in a meeting: subtitle credits from Whisper's
        /// training data. A segment that is only one of these is dropped.
        /// Matching ignores case, punctuation and diacritics.
        public var creditLines = Self.defaultCreditLines
        /// Phrases people DO say, but which Whisper also invents over silence.
        /// Dropped only when the audio under the segment is silent.
        public var silencePhrases = Self.defaultSilencePhrases

        public init() {}

        public static let defaultCreditLines = [
            "Subtitles by the Amara.org community",
            "Transcription by CastingWords",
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
            // The ivrit.ai models learned this from Knesset recordings. It is
            // also real speech in a Knesset excerpt, so it needs silence too.
            "תודה רבה אדוני יושב ראש הכנסת",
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
    /// `isSilent` is called only for segments the text rules flag.
    public static func apply(
        _ segments: [TranscriptSegment],
        rules: Rules = .standard,
        isSilent: @escaping SilenceCheck = { _ in false }
    ) -> Output {
        var report = Report()
        let phrases = PhraseSets(rules: rules)
        let evidence = Evidence(rules: rules, isSilent: isSilent)

        let kept = segments.filter { !isStockPhrase($0, phrases: phrases, isSilent: isSilent) }
        report.phraseSegmentsRemoved = segments.count - kept.count

        let trimmed = kept.map { seg -> TranscriptSegment in
            guard let text = collapseInnerLoops(seg.text, rules: rules), evidence.isLoop(seg) else { return seg }
            report.segmentsTrimmed += 1
            return TranscriptSegment(start: seg.start, end: seg.end, text: text, compressionRatio: seg.compressionRatio)
        }

        let collapsed = collapseSegmentLoops(trimmed, rules: rules, evidence: evidence)
        report.loopSegmentsRemoved = trimmed.count - collapsed.count
        return Output(segments: collapsed, report: report)
    }

    /// Evidence that a flagged segment is a loop and not real speech.
    struct Evidence {
        let rules: Rules
        let isSilent: SilenceCheck

        func isLoop(_ seg: TranscriptSegment) -> Bool {
            if let ratio = seg.compressionRatio, ratio > rules.loopCompressionRatio { return true }
            return isSilent(seg)
        }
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

    static func isStockPhrase(_ seg: TranscriptSegment, phrases: PhraseSets, isSilent: SilenceCheck) -> Bool {
        let key = normalize(seg.text)
        if phrases.credit.contains(key) { return true }
        return phrases.silence.contains(key) && isSilent(seg)
    }

    // MARK: - Loops across segments

    /// In each run of identical consecutive segments that forms a loop, keep
    /// the first segment and remove each later one that has loop evidence.
    static func collapseSegmentLoops(
        _ segments: [TranscriptSegment],
        rules: Rules,
        evidence: Evidence
    ) -> [TranscriptSegment] {
        let keys = segments.map { loopKey($0.text) }
        var result: [TranscriptSegment] = []
        var start = 0
        while start < segments.count {
            var end = start + 1
            while end < segments.count, !keys[start].isEmpty, keys[end] == keys[start] {
                end += 1
            }
            let words = keys[start].split(separator: " ").count
            for group in loopGroups(Array(segments[start..<end]), unitWords: words, rules: rules) {
                guard group.isLoop, let head = group.segments.first else {
                    result += group.segments
                    continue
                }
                result.append(head)
                result += group.segments.dropFirst().filter { !evidence.isLoop($0) }
            }
            start = end
        }
        return result
    }

    private struct Group {
        let segments: [TranscriptSegment]
        let isLoop: Bool
    }

    /// Split a run of identical segments into groups and mark each group a
    /// loop candidate or not. See `Rules` for the thresholds.
    private static func loopGroups(_ run: [TranscriptSegment], unitWords: Int, rules: Rules) -> [Group] {
        if unitWords > rules.shortUnitMaxWords, run.count >= rules.longUnitAnySpacingRepeats {
            return [Group(segments: run, isLoop: true)]
        }
        let minRepeats = rules.minRepeats(forUnitWords: unitWords)
        var groups: [Group] = []
        var current: [TranscriptSegment] = []
        func flush() {
            guard !current.isEmpty else { return }
            groups.append(Group(segments: current, isLoop: current.count >= minRepeats))
            current = []
        }
        for seg in run {
            if let last = current.last, seg.start - last.end > rules.maxLoopGap {
                flush()
            }
            current.append(seg)
        }
        flush()
        return groups
    }

    // MARK: - Loops inside one segment

    /// The text with every in-segment loop cut back to one copy, or `nil`
    /// when the text has no loop. Words keep their original spelling;
    /// matching ignores case and diacritics but not punctuation.
    static func collapseInnerLoops(_ text: String, rules: Rules) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let keys = words.map(fold)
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

    /// Loose key for the stock-phrase lists: lowercase, no special tokens,
    /// diacritics (Hebrew niqqud) or punctuation. Dashes, the Hebrew maqaf
    /// included, become word breaks.
    static func normalize(_ text: String) -> String {
        let scalars = fold(stripTokens(text)).unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || dashes.contains(scalar) { return " " }
            return CharacterSet.alphanumerics.contains(scalar) ? scalar : nil
        }
        return collapseWhitespace(String(String.UnicodeScalarView(scalars)))
    }

    /// Strict key for loop detection: like `normalize`, but punctuation stays,
    /// because a comma can change the meaning ("לא, הסכמתי" against "לא הסכמתי").
    /// Only end-of-sentence marks are ignored.
    static func loopKey(_ text: String) -> String {
        var scalars = Array(collapseWhitespace(fold(stripTokens(text))).unicodeScalars)
        while let last = scalars.last, sentenceEnds.contains(last) || last == " " {
            scalars.removeLast()
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Hyphens and dashes, with the Hebrew maqaf (U+05BE).
    private static let dashes = CharacterSet(charactersIn: "-\u{05BE}\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}")
    private static let sentenceEnds = CharacterSet(charactersIn: ".!?\u{2026}")

    private static func stripTokens(_ text: String) -> String {
        text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: " ", options: .regularExpression)
    }

    /// Lowercase and drop diacritics. `folding` keeps Hebrew points, so marks
    /// (`nonBaseCharacters`) are dropped explicitly.
    private static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.filter { !CharacterSet.nonBaseCharacters.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
