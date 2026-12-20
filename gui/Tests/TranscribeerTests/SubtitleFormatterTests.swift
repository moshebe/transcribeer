import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

struct SubtitleFormatterTests {
    private func line(_ start: Double, _ end: Double, _ speaker: String, _ text: String) -> TranscriptLine {
        TranscriptLine(id: 0, start: start, end: end, speaker: speaker, text: text)
    }

    @Test("Timestamps", arguments: [
        (0.0, ",", "00:00:00,000"),
        (3.5, ",", "00:00:03,500"),
        (3.5, ".", "00:00:03.500"),
        (61.001, ".", "00:01:01.001"),
        (0.9996, ",", "00:00:01,000"),
        (5_999.0, ",", "01:39:59,000"),
        (6_000.0, ",", "01:40:00,000"),
        (360_000.0, ",", "100:00:00,000"),
        (-1.0, ",", "00:00:00,000"),
        (.infinity, ",", "00:00:00,000"),
        (.nan, ".", "00:00:00.000"),
    ])
    func timestamp(seconds: Double, separator: String, expected: String) {
        #expect(SubtitleFormatter.timestamp(seconds, separator: separator) == expected)
    }

    @Test("SRT numbers the cues from 1 and prefixes the speaker")
    func srt() {
        let text = SubtitleFormatter.format(
            [line(0.5, 3, "You", "Hello"), line(3, 6_010, "Them", "Hi there")],
            as: .srt,
        )
        #expect(text == """
            1
            00:00:00,500 --> 00:00:03,000
            [You] Hello

            2
            00:00:03,000 --> 01:40:10,000
            [Them] Hi there

            """)
    }

    @Test("VTT starts with the WEBVTT header and uses voice tags")
    func vtt() {
        let text = SubtitleFormatter.format([line(1, 2.25, "You", "Tom & <Jerry>")], as: .vtt)
        #expect(text == """
            WEBVTT

            00:00:01.000 --> 00:00:02.250
            <v You>Tom &amp; &lt;Jerry&gt;

            """)
    }

    @Test("An empty transcript gives an empty SRT and a header-only VTT")
    func emptyTranscript() {
        #expect(SubtitleFormatter.format([], as: .srt).isEmpty)
        #expect(SubtitleFormatter.format([], as: .vtt) == "WEBVTT\n")
    }

    @Test("Lines without text are skipped and the numbering has no gaps")
    func skipsEmptyText() {
        let text = SubtitleFormatter.format(
            [line(0, 1, "A", ""), line(1, 2, "B", "kept")],
            as: .srt,
        )
        #expect(text.hasPrefix("1\n00:00:01,000"))
        #expect(!text.contains("[A]"))
    }

    @Test("A cue never ends before it starts")
    func endClamped() {
        let text = SubtitleFormatter.format([line(5, 2, "A", "x")], as: .srt)
        #expect(text.contains("00:00:05,000 --> 00:00:05,000"))
    }

    @Test("Hebrew text and speaker names pass through unchanged", arguments: SubtitleFormat.allCases)
    func hebrew(format: SubtitleFormat) {
        let text = SubtitleFormatter.format([line(0, 2, "דנה", "שלום עולם")], as: format)
        #expect(text.contains("דנה"))
        #expect(text.contains("שלום עולם"))
    }

    @Test("A transcript.txt line over 99 minutes parses and formats to the same hour")
    func fromTranscriptText() {
        let lines = TranscriptParser.parse("[100:00 -> 100:05] You: late words\n")
        let text = SubtitleFormatter.format(lines, as: .vtt)
        #expect(text.contains("01:40:00.000 --> 01:40:05.000"))
    }

    @Test("The exporter writes only the enabled formats and ignores unknown names")
    func exporterWritesEnabled() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logs = SubtitleExporter.export(
            transcript: "[00:00 -> 00:02] You: hi\n", to: dir, formatNames: ["srt", "docx"],
        )
        #expect(logs == ["subtitles: wrote transcript.srt"])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.srt").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.vtt").path))
        #expect(SubtitleExporter.export(transcript: "x", to: dir, formatNames: []).isEmpty)
    }

    @Test("A failed write is reported as a log line, not thrown")
    func exporterReportsFailure() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logs = SubtitleExporter.export(
            transcript: "[00:00 -> 00:02] You: hi\n", to: missing, formatNames: ["vtt"],
        )
        #expect(logs.count == 1)
        #expect(logs[0].hasPrefix("subtitles: could not write transcript.vtt"))
    }
}
