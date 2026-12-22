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
    spacing: Double = 2,
    compressionRatio: Double? = nil
) -> [TranscriptSegment] {
    (0..<count).map { idx in
        let begin = start + Double(idx) * spacing
        return TranscriptSegment(start: begin, end: begin + duration, text: text, compressionRatio: compressionRatio)
    }
}

/// Which audio the test treats as silent.
enum Audio: Sendable {
    case speech
    case silence

    var check: HallucinationFilter.SilenceCheck {
        switch self {
        case .speech: { _ in false }
        case .silence: { _ in true }
        }
    }
}

// MARK: - Loops across segments

struct HallucinationFilterSegmentLoopTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let input: [TranscriptSegment]
        var audio = Audio.speech
        let expectedCount: Int
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        // Loops with evidence collapse to one copy.
        Case(
            name: "119 copies over silent audio collapse to one",
            input: repeated("I think we should ship it on Monday.", count: 119),
            audio: .silence,
            expectedCount: 1
        ),
        Case(
            name: "119 copies 30 s apart over silent audio collapse to one",
            input: repeated("I think we should ship it on Monday.", count: 119, spacing: 30),
            audio: .silence,
            expectedCount: 1
        ),
        Case(
            name: "a loop the decoder marked repetitive collapses over speech audio",
            input: repeated("I think we should ship it on Monday.", count: 6, compressionRatio: 3.1),
            expectedCount: 1
        ),
        Case(
            name: "Hebrew sentence loop over silent audio collapses",
            input: repeated("אני חושב שזה בסדר גמור.", count: 12),
            audio: .silence,
            expectedCount: 1
        ),
        Case(
            name: "case, special tokens and the final mark do not hide a loop",
            input: [
                TranscriptSegment(start: 0, end: 2, text: "Thank you so much for that."),
                TranscriptSegment(start: 2, end: 4, text: "thank you so much for that"),
                TranscriptSegment(start: 4, end: 6, text: "Thank you so much for that!"),
                TranscriptSegment(start: 6, end: 8, text: "<|6.00|> Thank you so much for that. <|8.00|>"),
            ],
            audio: .silence,
            expectedCount: 1
        ),
        Case(
            name: "short unit repeated 8 times back to back over silence collapses",
            input: repeated("Yes.", count: 8, duration: 1, spacing: 1),
            audio: .silence,
            expectedCount: 1
        ),
        // Repetition alone, with no evidence, never deletes.
        Case(
            name: "the same answer on ten separate votes stays (speech audio, normal ratio)",
            input: repeated("I agree with that.", count: 10, duration: 1.5, spacing: 40, compressionRatio: 1.2),
            expectedCount: 10
        ),
        Case(
            name: "119 back-to-back copies stay when nothing says they are not speech",
            input: repeated("I think we should ship it on Monday.", count: 119),
            expectedCount: 119
        ),
        Case(
            name: "a loop keeps the copies that are over speech audio",
            input: repeated("Can you hear me now?", count: 5, compressionRatio: 1.1),
            expectedCount: 5
        ),
        // Real repeated speech below the thresholds stays even over silence.
        Case(
            name: "yes, yes as two segments stays",
            input: repeated("Yes.", count: 2, duration: 0.5, spacing: 0.7),
            audio: .silence,
            expectedCount: 2
        ),
        Case(
            name: "short unit repeated 7 times back to back stays",
            input: repeated("Yes.", count: 7, duration: 1, spacing: 1),
            audio: .silence,
            expectedCount: 7
        ),
        Case(
            name: "short answers to many questions (spaced out) stay, at any count",
            input: repeated("Yeah.", count: 40, duration: 0.6, spacing: 15),
            audio: .silence,
            expectedCount: 40
        ),
        Case(
            name: "Hebrew short answer repeated stays",
            input: repeated("כן.", count: 3, duration: 0.5, spacing: 0.8),
            audio: .silence,
            expectedCount: 3
        ),
        Case(
            name: "a sentence said 3 times back to back stays",
            input: repeated("Can you hear me?", count: 3, duration: 1.5, spacing: 2),
            audio: .silence,
            expectedCount: 3
        ),
        Case(
            name: "a run broken by other speech is not one run",
            input: repeated("Can you hear me now?", count: 3)
                + [TranscriptSegment(start: 6, end: 7, text: "Hello?")]
                + repeated("Can you hear me now?", count: 3, from: 7),
            audio: .silence,
            expectedCount: 7
        ),
        // A comma changes the meaning: "No, I agreed" against "I did not agree".
        Case(
            name: "Hebrew lines that differ only by a comma are not one loop",
            input: [
                TranscriptSegment(start: 0, end: 2, text: "לא, הסכמתי להצעה."),
                TranscriptSegment(start: 2, end: 4, text: "לא הסכמתי להצעה."),
                TranscriptSegment(start: 4, end: 6, text: "לא, הסכמתי להצעה."),
                TranscriptSegment(start: 6, end: 8, text: "לא הסכמתי להצעה."),
            ],
            audio: .silence,
            expectedCount: 4
        ),
    ]

    @Test(arguments: cases)
    func collapse(_ testCase: Case) {
        let output = HallucinationFilter.apply(testCase.input, isSilent: testCase.audio.check)
        #expect(output.segments.count == testCase.expectedCount)
        #expect(output.report.loopSegmentsRemoved == testCase.input.count - testCase.expectedCount)
    }

    @Test("A collapsed loop keeps its first segment unchanged")
    func keepsFirstSegment() throws {
        let input = repeated("We will look at the numbers next week.", count: 6, from: 42)
        let output = HallucinationFilter.apply(input, isSilent: Audio.silence.check)
        let kept = try #require(output.segments.first)
        #expect(output.segments.count == 1)
        #expect(kept.start == 42)
        #expect(kept.end == 44)
        #expect(kept.text == "We will look at the numbers next week.")
    }

    @Test("Only the copies over silent audio are removed from a loop")
    func removesOnlySilentCopies() {
        let input = repeated("Let us move on to the next item.", count: 6)
        let output = HallucinationFilter.apply(input) { seg in seg.start >= 6 }
        #expect(output.segments.map(\.start) == [0, 2, 4])
    }

    @Test("A back-to-back loop inside a spaced run collapses; the spaced copies stay")
    func backToBackGroupInsideSpacedRun() {
        let spaced = repeated("Let us move on to the next item.", count: 2, spacing: 30)
        let loop = repeated("Let us move on to the next item.", count: 5, from: 100)
        let output = HallucinationFilter.apply(spaced + loop, isSilent: Audio.silence.check)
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
        ("לא, הסכמתי להצעה לא הסכמתי להצעה לא, הסכמתי להצעה לא הסכמתי להצעה", nil),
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

    static let loopText = "go on go on go on go on go on go on go on go on"

    @Test(
        "apply() trims an in-segment loop only with evidence",
        arguments: [
            (nil, Audio.speech, false),
            (1.3, Audio.speech, false),
            (2.9, Audio.speech, true),
            (nil, Audio.silence, true),
        ] as [(Double?, Audio, Bool)]
    )
    func applyNeedsEvidence(ratio: Double?, audio: Audio, trimmed: Bool) throws {
        let seg = TranscriptSegment(start: 3, end: 30, text: Self.loopText, compressionRatio: ratio)
        let output = HallucinationFilter.apply([seg], isSilent: audio.check)
        let kept = try #require(output.segments.first)
        #expect(kept.text == (trimmed ? "go on" : Self.loopText))
        #expect(kept.start == 3)
        #expect(kept.end == 30)
        #expect(output.report == .init(segmentsTrimmed: trimmed ? 1 : 0))
    }
}

// MARK: - Stock phrases

struct HallucinationFilterPhraseTests {
    @Test(arguments: [
        // Credit lines: dropped with or without silence.
        ("Subtitles by the Amara.org community", Audio.speech, true),
        ("Transcription by CastingWords", Audio.speech, true),
        // Silence phrases: dropped only over silent audio.
        ("Thank you.", Audio.silence, true),
        ("Thanks for watching!", Audio.silence, true),
        ("תודה רבה.", Audio.silence, true),
        ("תודה־רבה.", Audio.silence, true),       // maqaf is a word break
        ("you", Audio.silence, true),
        ("תודה רבה אדוני יושב ראש הכנסת.", Audio.silence, true),
        ("Thank you.", Audio.speech, false),       // a real, quiet thank you
        ("תודה רבה.", Audio.speech, false),
        ("Bye.", Audio.speech, false),
        ("תודה רבה אדוני יושב ראש הכנסת.", Audio.speech, false),  // a real Knesset excerpt
        // Not the whole segment: never dropped.
        ("Thank you for the update.", Audio.silence, false),
        ("Subtitles by the Amara.org community are great", Audio.speech, false),
    ] as [(String, Audio, Bool)])
    func drop(text: String, audio: Audio, dropped: Bool) {
        let seg = TranscriptSegment(start: 0, end: 2, text: text)
        let output = HallucinationFilter.apply([seg], isSilent: audio.check)
        #expect(output.segments.isEmpty == dropped)
        #expect(output.report.phraseSegmentsRemoved == (dropped ? 1 : 0))
    }

    @Test("A high decoder compression ratio alone does not drop a silence phrase")
    func compressionRatioIsNotSilence() {
        let seg = TranscriptSegment(start: 0, end: 2, text: "Thank you.", compressionRatio: 3.5)
        #expect(HallucinationFilter.apply([seg]).segments.count == 1)
    }
}

// MARK: - Normalization and rules

struct HallucinationFilterNormalizeTests {
    @Test(arguments: [
        ("  Hello,   WORLD!  ", "hello world"),
        ("<|0.00|> Thank you. <|2.00|>", "thank you"),
        ("תּוֹדָה רַבָּה", "תודה רבה"),
        ("תודה־רבה", "תודה רבה"),
        ("follow-up", "follow up"),
        ("Amara.org", "amaraorg"),
        ("...", ""),
    ])
    func normalize(input: String, expected: String) {
        #expect(HallucinationFilter.normalize(input) == expected)
    }

    @Test(arguments: [
        ("Thank you.", "thank you"),
        ("<|0.00|> Thank you! <|2.00|>", "thank you"),
        ("לא, הסכמתי להצעה.", "לא, הסכמתי להצעה"),
        ("לא הסכמתי להצעה", "לא הסכמתי להצעה"),
        ("Wait... ", "wait"),
    ])
    func loopKey(input: String, expected: String) {
        #expect(HallucinationFilter.loopKey(input) == expected)
    }

    @Test("Thresholds are injectable")
    func customRules() {
        var rules = HallucinationFilter.Rules()
        rules.longUnitMinRepeats = 3
        let input = repeated("Can you hear me?", count: 3)
        #expect(HallucinationFilter.apply(input, isSilent: Audio.silence.check).segments.count == 3)
        #expect(HallucinationFilter.apply(input, rules: rules, isSilent: Audio.silence.check).segments.count == 1)
    }

    @Test("Empty input gives empty output and an empty report")
    func empty() {
        let output = HallucinationFilter.apply([])
        #expect(output.segments.isEmpty)
        #expect(output.report.isEmpty)
    }

    @Test("The silence check runs only for flagged segments")
    func silenceCheckIsLazy() {
        var calls = 0
        let input = [
            TranscriptSegment(start: 0, end: 2, text: "Good morning, everyone."),
            TranscriptSegment(start: 2, end: 4, text: "Let us start."),
        ]
        _ = HallucinationFilter.apply(input) { _ in
            calls += 1
            return true
        }
        #expect(calls == 0)
    }
}

// MARK: - Audio level map

struct AudioLevelMapTests {
    /// 0.1 s frames: speech 0–1 s, silence 1–9 s, speech 9–10 s.
    static let map = AudioLevelMap(
        frameSeconds: 0.1,
        peaks: Array(repeating: 0.3, count: 10) + Array(repeating: 0, count: 80) + Array(repeating: 0.3, count: 10)
    )

    @Test(arguments: [
        (2.0, 8.0, true),     // inside the pause
        (0.8, 9.2, true),     // edges reach into speech by less than the margin
        (0.0, 5.0, false),    // covers speech
        (5.0, 9.6, false),    // runs into speech past the margin
        (3.0, 3.4, false),    // too short to check
        (8.0, 20.0, false),   // past the end of the file
    ])
    func isSilent(start: Double, end: Double, expected: Bool) {
        #expect(Self.map.isSilent(from: start, to: end) == expected)
    }

    @Test("A quiet but non-zero signal is not silence")
    func quietSignal() {
        let map = AudioLevelMap(frameSeconds: 0.1, peaks: Array(repeating: 0.002, count: 100))
        #expect(!map.isSilent(from: 1, to: 9))
    }

    @Test("Without a file there is no evidence")
    func noFile() {
        let check = AudioLevelMap.lazySilenceCheck(url: nil)
        #expect(!check(TranscriptSegment(start: 0, end: 10, text: "x")))
        let missing = AudioLevelMap.lazySilenceCheck(url: URL(fileURLWithPath: "/nonexistent/audio.wav"))
        #expect(!missing(TranscriptSegment(start: 0, end: 10, text: "x")))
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
        #expect(options.maxInitialTimestamp == 1.0)
        #expect(options.skipSpecialTokens)
        // Off before and after the WhisperKit 1.x upgrade; turning it on needs its own e2e run.
        #expect(!options.suppressBlank)
        #expect(options.chunkingStrategy == .vad)
        #expect(options.language == (language == "auto" ? nil : language))
        #expect(options.detectLanguage == (language == "auto"))
    }
}
