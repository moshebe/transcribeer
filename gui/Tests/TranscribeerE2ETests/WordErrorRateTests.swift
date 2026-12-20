import Foundation
import Testing
import TranscribeerCore
import TranscribeerSessions
@testable import TranscribeerE2E

struct WordErrorRateTests {
    @Test("WER counts substitutions, deletions and insertions", arguments: [
        ("the cat sat", "the cat sat", 0.0),
        ("the cat sat", "the dog sat", 1.0 / 3),
        ("the cat sat", "the sat", 1.0 / 3),
        ("the cat sat", "the cat sat down", 1.0 / 3),
        ("the cat sat", "", 1.0),
        ("", "", 0.0),
        ("", "noise", 1.0),
    ])
    func computesWER(reference: String, hypothesis: String, expected: Double) {
        #expect(abs(WordErrorRate.compute(reference: reference, hypothesis: hypothesis) - expected) < 1e-9)
    }

    @Test("Case and punctuation don't count as errors")
    func normalizesCaseAndPunctuation() {
        #expect(WordErrorRate.compute(reference: "Hi Sarah, thanks!", hypothesis: "hi sarah thanks") == 0)
    }

    @Test("Hebrew maqaf and niqqud are normalized")
    func normalizesHebrew() {
        #expect(WordErrorRate.words("יושב-ראש") == ["יושב", "ראש"])
        #expect(WordErrorRate.words("שָׁלוֹם") == ["שלום"])
        #expect(WordErrorRate.compute(reference: "פרק 273.", hypothesis: "פרק 273") == 0)
    }
}

struct FixtureScoreTests {
    private let expected = [
        SpeechFixture.Turn(speaker: "You", text: "hello there"),
        SpeechFixture.Turn(speaker: "Them", text: "general greeting"),
    ]

    private func line(_ speaker: String, _ text: String, at start: Double) -> TranscriptLine {
        TranscriptLine(id: Int(start), start: start, end: start + 1, speaker: speaker, text: text)
    }

    @Test("A correct transcript passes")
    func correctTranscriptPasses() {
        let score = FixtureScore(
            expected: expected,
            transcript: [line("You", "Hello there.", at: 0), line("Them", "General greeting.", at: 2)],
            limit: 0.1,
        )
        #expect(score.passed)
        #expect(score.overallWER == 0)
    }

    @Test("Swapped speaker labels fail even when the words are right")
    func swappedSpeakersFail() {
        let score = FixtureScore(
            expected: expected,
            transcript: [line("Them", "hello there", at: 0), line("You", "general greeting", at: 2)],
            limit: 0.5,
        )
        #expect(score.overallWER == 0)
        #expect(score.speakerWER["You"] == 1)
        #expect(!score.passed)
    }

    @Test("A label the fixture doesn't expect fails")
    func unexpectedSpeakerFails() {
        let score = FixtureScore(
            expected: expected,
            transcript: [
                line("You", "hello there", at: 0),
                line("Them", "general greeting", at: 2),
                line("UNKNOWN", "x", at: 3),
            ],
            limit: 1,
        )
        #expect(score.unexpectedSpeakers == ["UNKNOWN"])
        #expect(!score.passed)
    }
}

struct SpeechFixtureTests {
    private static let fixturesRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // TranscribeerE2ETests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // gui
        .deletingLastPathComponent() // repo root
        .appendingPathComponent("tests/e2e/fixtures", isDirectory: true)

    @Test("Expected text parses 'Label: text' lines")
    func parsesExpected() throws {
        let turns = try SpeechFixture.parseExpected(
            "You: Hi: there\n\nThem: Hello\n",
            url: URL(fileURLWithPath: "/tmp/expected.txt"),
        )
        #expect(turns == [.init(speaker: "You", text: "Hi: there"), .init(speaker: "Them", text: "Hello")])
    }

    @Test("A line without a label is rejected")
    func rejectsUnlabeledLine() {
        #expect(throws: SpeechFixture.LoadError.self) {
            try SpeechFixture.parseExpected("no label here", url: URL(fileURLWithPath: "/tmp/expected.txt"))
        }
    }

    /// Guards the committed fixtures, so a broken one fails `swift test`
    /// instead of the slow `make e2e` run.
    @Test("Every committed fixture loads and has a sane limit")
    func committedFixturesLoad() throws {
        let fixtures = try SpeechFixture.discover(in: Self.fixturesRoot, matching: nil)
        #expect(fixtures.count >= 4)
        for fixture in fixtures {
            #expect((0...1).contains(fixture.metadata.maxWER), "\(fixture.name)")
            #expect(!fixture.expected.isEmpty, "\(fixture.name)")
        }
        let twoSource = fixtures.filter { $0.speakers.count > 1 }
        #expect(!twoSource.isEmpty, "need at least one two-source fixture")
        for fixture in twoSource {
            let files = ["audio.mic.m4a", "audio.sys.m4a", "timing.json"]
            for file in files {
                #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent(file).path))
            }
        }
    }
}
