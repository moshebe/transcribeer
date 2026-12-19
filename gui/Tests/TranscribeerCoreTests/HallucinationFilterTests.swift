import Foundation
import Testing
@testable import TranscribeerCore

// MARK: - Fixtures

/// `count` copies of `text`, `spacing` seconds apart (start to start), each `duration` long.
private func repeated(
    _ text: String,
    count: Int,
    from start: Double = 0,
    duration: Double = 2,
    spacing: Double = 2
) -> [TranscriptSegment] {
    (0..<count).map { idx in
        let begin = start + Double(idx) * spacing
        return TranscriptSegment(start: begin, end: begin + duration, text: text)
    }
}

private func texts(_ segments: [TranscriptSegment]) -> [String] {
    segments.map(\.text)
}

// MARK: - Loops across segments

struct HallucinationFilterSegmentLoopTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let input: [TranscriptSegment]
        let expectedCount: Int
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        // A long decoder loop: one sentence 119 times, back to back.
        Case(
            name: "119 back-to-back copies of a sentence collapse to one",
            input: repeated("I think we should ship it on Monday.", count: 119),
            expectedCount: 1
        ),
        Case(
            name: "119 copies 30 s apart (one per silent window) collapse to one",
            input: repeated("I think we should ship it on Monday.", count: 119, spacing: 30),
            expectedCount: 1
        ),
        Case(
            name: "Hebrew sentence loop collapses",
            input: repeated("אני חושב שזה בסדר גמור.", count: 12),
            expectedCount: 1
        ),
        Case(
            name: "case and punctuation do not hide a loop",
            input: [
                TranscriptSegment(start: 0, end: 2, text: "Thank you so much for that."),
                TranscriptSegment(start: 2, end: 4, text: "thank you so much for that"),
                TranscriptSegment(start: 4, end: 6, text: "Thank you, so much for that!"),
                TranscriptSegment(start: 6, end: 8, text: "<|6.00|> Thank you so much for that. <|8.00|>"),
            ],
            expectedCount: 1
        ),
        Case(
            name: "short unit repeated 8 times back to back collapses",
            input: repeated("Yes.", count: 8, duration: 1, spacing: 1),
            expectedCount: 1
        ),
        // False positives: real repeated speech stays.
        Case(
            name: "yes, yes as two segments stays",
            input: repeated("Yes.", count: 2, duration: 0.5, spacing: 0.7),
            expectedCount: 2
        ),
        Case(
            name: "short unit repeated 7 times back to back stays",
            input: repeated("Yes.", count: 7, duration: 1, spacing: 1),
            expectedCount: 7
        ),
        Case(
            name: "short answers to many questions (spaced out) stay, at any count",
            input: repeated("Yeah.", count: 40, duration: 0.6, spacing: 15),
            expectedCount: 40
        ),
        Case(
            name: "Hebrew short answer repeated stays",
            input: repeated("כן.", count: 3, duration: 0.5, spacing: 0.8),
            expectedCount: 3
        ),
        Case(
            name: "a sentence said 3 times back to back stays",
            input: repeated("Can you hear me?", count: 3, duration: 1.5, spacing: 2),
            expectedCount: 3
        ),
        Case(
            name: "a sentence said 9 times with long pauses stays",
            input: repeated("I agree with that.", count: 9, duration: 1.5, spacing: 20),
            expectedCount: 9
        ),
        Case(
            name: "a run broken by other speech is not one run",
            input: repeated("Can you hear me now?", count: 3)
                + [TranscriptSegment(start: 6, end: 7, text: "Hello?")]
                + repeated("Can you hear me now?", count: 3, from: 7),
            expectedCount: 7
        ),
    ]

    @Test(arguments: cases)
    func collapse(_ testCase: Case) {
        let output = HallucinationFilter.apply(testCase.input)
        #expect(output.segments.count == testCase.expectedCount)
        #expect(output.report.loopSegmentsRemoved == testCase.input.count - testCase.expectedCount)
    }

    @Test("A collapsed loop keeps its first segment unchanged")
    func keepsFirstSegment() throws {
        let input = repeated("We will look at the numbers next week.", count: 6, from: 42)
        let output = HallucinationFilter.apply(input)
        let kept = try #require(output.segments.first)
        #expect(output.segments.count == 1)
        #expect(kept.start == 42)
        #expect(kept.end == 44)
        #expect(kept.text == "We will look at the numbers next week.")
    }

    @Test("A back-to-back loop inside a spaced run collapses; the spaced copies stay")
    func backToBackGroupInsideSpacedRun() {
        let spaced = repeated("Let us move on to the next item.", count: 2, spacing: 30)
        let loop = repeated("Let us move on to the next item.", count: 5, from: 100)
        let output = HallucinationFilter.apply(spaced + loop)
        #expect(output.segments.map(\.start) == [0, 30, 100])
    }
}

// MARK: - Loops inside one segment

struct HallucinationFilterInnerLoopTests {
    @Test(arguments: [
        // Real speech: no change.
        ("Yes, yes.", nil),
        ("no no no no", nil),
        ("Thank you. Thank you. Thank you.", nil),
        ("very very very very very very very good", nil),
        ("כן כן כן", nil),
        ("Can you hear me? Can you hear me? Can you hear me?", nil),
        // Loops: cut back to one copy.
        ("we will go we will go we will go we will go", "we will go"),
        (
            "OK so I think we should go. I think we should go. I think we should go. I think we should go. Bye",
            "OK so I think we should go. Bye"
        ),
        ("the the the the the the the the", "the"),
        ("Yes. Yes. Yes. Yes. Yes. Yes. Yes. Yes. Yes. Yes.", "Yes."),
        ("אני לא יודע אני לא יודע אני לא יודע אני לא יודע אני לא יודע", "אני לא יודע"),
    ] as [(String, String?)])
    func collapse(input: String, expected: String?) {
        #expect(HallucinationFilter.collapseInnerLoops(input, rules: .standard) == expected)
    }

    @Test("apply() counts a trimmed segment and keeps its timing")
    func applyCountsTrim() throws {
        let seg = TranscriptSegment(start: 3, end: 30, text: "go on go on go on go on go on go on go on go on")
        let output = HallucinationFilter.apply([seg])
        let kept = try #require(output.segments.first)
        #expect(kept.text == "go on")
        #expect(kept.start == 3)
        #expect(kept.end == 30)
        #expect(output.report == .init(segmentsTrimmed: 1))
    }
}

// MARK: - Stock phrases

struct HallucinationFilterPhraseTests {
    @Test(arguments: [
        // Credit lines: dropped with or without no-speech evidence.
        ("Subtitles by the Amara.org community", nil, true),
        ("Transcription by CastingWords", 0.1, true),
        ("תודה רבה אדוני יושב ראש הכנסת.", nil, true),
        // Silence phrases: dropped only with strong no-speech evidence.
        ("Thank you.", 0.85, true),
        ("Thanks for watching!", 0.6, true),
        ("תודה רבה.", 0.9, true),
        ("you", 0.95, true),
        ("Thank you.", nil, false),        // cloud backend without the signal
        ("Thank you.", 0.2, false),        // the model heard speech
        ("Thank you.", 0.59, false),
        ("תודה רבה.", 0.3, false),
        ("Bye.", nil, false),
        // Not the whole segment: never dropped.
        ("Thank you for the update.", 0.9, false),
        ("Subtitles by the Amara.org community are great", nil, false),
    ] as [(String, Double?, Bool)])
    func drop(text: String, noSpeechProb: Double?, dropped: Bool) {
        let seg = TranscriptSegment(start: 0, end: 2, text: text, noSpeechProb: noSpeechProb)
        let output = HallucinationFilter.apply([seg])
        #expect(output.segments.isEmpty == dropped)
        #expect(output.report.phraseSegmentsRemoved == (dropped ? 1 : 0))
    }
}

// MARK: - Normalization and rules

struct HallucinationFilterNormalizeTests {
    @Test(arguments: [
        ("  Hello,   WORLD!  ", "hello world"),
        ("<|0.00|> Thank you. <|2.00|>", "thank you"),
        ("תּוֹדָה רַבָּה", "תודה רבה"),
        ("Amara.org", "amaraorg"),
        ("...", ""),
    ])
    func normalize(input: String, expected: String) {
        #expect(HallucinationFilter.normalize(input) == expected)
    }

    @Test("Thresholds are injectable")
    func customRules() {
        var rules = HallucinationFilter.Rules()
        rules.longUnitMinRepeats = 3
        let input = repeated("Can you hear me?", count: 3)
        #expect(HallucinationFilter.apply(input).segments.count == 3)
        #expect(HallucinationFilter.apply(input, rules: rules).segments.count == 1)
    }

    @Test("Empty input gives empty output and an empty report")
    func empty() {
        let output = HallucinationFilter.apply([])
        #expect(output.segments.isEmpty)
        #expect(output.report.isEmpty)
    }
}

// MARK: - Decoding options

struct WhisperDecodingOptionsTests {
    @Test(arguments: ["en", "he", "auto"])
    func thresholdsArePinned(language: String) {
        let options = ChunkedTranscriber.decodingOptions(language: language)
        #expect(options.compressionRatioThreshold == 2.4)
        #expect(options.logProbThreshold == -1.0)
        #expect(options.firstTokenLogProbThreshold == -1.5)
        #expect(options.noSpeechThreshold == 0.6)
        #expect(options.temperatureFallbackCount == 5)
        #expect(options.skipSpecialTokens)
        #expect(options.suppressBlank)
        #expect(options.chunkingStrategy == .vad)
        #expect(options.language == (language == "auto" ? nil : language))
        #expect(options.detectLanguage == (language == "auto"))
    }
}
