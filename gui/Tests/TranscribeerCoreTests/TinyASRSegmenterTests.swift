import Foundation
import Testing
@testable import TranscribeerCore

struct TinyASRSegmenterTests {
    private func word(_ text: String, _ start: Double, _ end: Double, join: Bool = false) -> TinyASRWord {
        TinyASRWord(text: text, start: start, end: end, join: join)
    }

    @Test("A segment ends at the end of a sentence")
    func splitsOnSentenceEnd() {
        let segments = TinyASRSegmenter.segments(from: [
            word("Good", 0.0, 0.2),
            word("morning.", 0.3, 0.8),
            word("How", 1.0, 1.2),
            word("are", 1.2, 1.4),
            word("you?", 1.4, 1.9),
        ])

        #expect(segments.map(\.text) == ["Good morning.", "How are you?"])
        #expect(segments.map(\.start) == [0.0, 1.0])
        #expect(segments.map(\.end) == [0.8, 1.9])
    }

    @Test("A closing quote after the punctuation still ends the sentence")
    func sentenceEndBeforeClosingQuote() {
        let segments = TinyASRSegmenter.segments(from: [
            word("He", 0, 0.2),
            word("said", 0.2, 0.4),
            word("\"no.\"", 0.4, 0.8),
            word("Then", 1.0, 1.2),
        ])

        #expect(segments.map(\.text) == ["He said \"no.\"", "Then"])
    }

    @Test("A long pause starts a new segment without punctuation")
    func splitsOnPause() {
        let segments = TinyASRSegmenter.segments(from: [
            word("first", 0, 0.5),
            word("second", 0.5 + TinyASRSegmenter.maxPauseSeconds + 0.1, 3.0),
        ])

        #expect(segments.map(\.text) == ["first", "second"])
    }

    @Test("Text without punctuation is cut at the maximum segment length")
    func splitsLongRuns() {
        // One word each second, no pause and no punctuation, for 70 s.
        let words = (0..<70).map { word("w\($0)", Double($0), Double($0) + 1) }

        let segments = TinyASRSegmenter.segments(from: words)

        #expect(segments.count == 3)
        #expect(segments.allSatisfy { $0.end - $0.start <= TinyASRSegmenter.maxSegmentSeconds })
        #expect(segments.flatMap { $0.text.split(separator: " ") }.count == 70)
    }

    @Test("A joined word has no space before it")
    func joinedWords() {
        let segments = TinyASRSegmenter.segments(from: [
            word("今天", 0, 0.4),
            word("天气", 0.4, 0.8, join: true),
            word("好。", 0.8, 1.2, join: true),
        ])

        #expect(segments.map(\.text) == ["今天天气好。"])
    }

    @Test("Empty and whitespace words give no segment")
    func ignoresEmptyWords() {
        #expect(TinyASRSegmenter.segments(from: []).isEmpty)
        #expect(TinyASRSegmenter.segments(from: [word("\n", 0, 0.1, join: true)]).isEmpty)
    }

    @Test("Decodes the library's JSON, where join is optional")
    func decodesWords() throws {
        let json = #"[{"text":"Hello,","start":0.52,"end":0.90},{"text":"好","start":1.00,"end":1.24,"join":true}]"#

        let words = try JSONDecoder().decode([TinyASRWord].self, from: Data(json.utf8))

        #expect(words == [
            TinyASRWord(text: "Hello,", start: 0.52, end: 0.90),
            TinyASRWord(text: "好", start: 1.00, end: 1.24, join: true),
        ])
    }
}

struct TinyASRModelCatalogTests {
    @Test("A language maps to the model that has it", arguments: [
        ("he", "he.tzf"),
        ("he-IL", "he.tzf"),
        ("HE", "he.tzf"),
        ("en", "en-es-it-pt.tzf"),
        ("en_US", "en-es-it-pt.tzf"),
        ("es", "en-es-it-pt.tzf"),
    ])
    func modelForLanguage(code: String, file: String) {
        #expect(TinyASRModelCatalog.model(forLanguage: code)?.file.name == file)
    }

    @Test("A language without a model gives nil", arguments: ["fr", "auto", ""])
    func noModel(code: String) {
        #expect(TinyASRModelCatalog.model(forLanguage: code) == nil)
    }

    @Test("Every auto-detect language has a model")
    func autoDetectLanguagesHaveModels() {
        for code in TinyASRModelCatalog.autoDetectLanguages {
            #expect(TinyASRModelCatalog.model(forLanguage: code) != nil)
        }
    }

    @Test("Download URLs point at the pinned revision")
    func downloadURL() {
        let url = TinyASRModelCatalog.hebrew.file.downloadURL.absoluteString

        #expect(url == "https://huggingface.co/TelegramMessenger/TinyASR/resolve/"
            + "\(TinyASRModelCatalog.revision)/models/he.tzf.gz")
    }
}
