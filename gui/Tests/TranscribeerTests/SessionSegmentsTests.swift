import Foundation
import Testing
import TranscribeerCore
import TranscribeerSessions
@testable import TranscribeerApp

/// `segments.json`: read and write, versions, split, clean-up, and the
/// segments every backend passes through `labelAndMerge`.
struct SessionSegmentsTests {
    static let sample = SessionSegments(segments: [
        .init(source: .mic, start: 0.25, end: 3.5, text: "Good morning."),
        .init(source: .sys, start: 2, end: 4.75, text: "Morning, can you hear me?"),
        .init(source: .mic, start: 61, end: 64.5, text: "Yes, loud and clear."),
    ])

    static func segment(_ start: Double, _ end: Double, _ text: String) -> TranscribeerCore.TranscriptSegment {
        TranscribeerCore.TranscriptSegment(start: start, end: end, text: text)
    }

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("segments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Round trip through the JSON text")
    func roundTrip() throws {
        let data = Data(try Self.sample.encoded().utf8)
        #expect(SessionSegments.decode(data) == Self.sample)
    }

    @Test("A missing or damaged file reads as nil")
    func missingOrDamaged() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(SessionSegments.read(dir) == nil)
        try Data("{not json".utf8).write(to: dir.appendingPathComponent(SessionSegments.fileName))
        #expect(SessionSegments.read(dir) == nil)
    }

    @Test("A newer version or an unknown source reads as nil; unknown fields are ignored")
    func versions() {
        let newer = #"{"version": 2, "segments": []}"#
        let unknownSource = #"{"version": 1, "segments": [{"source": "phone", "start": 0, "end": 1, "text": "x"}]}"#
        let extraField = #"""
        {"version": 1, "extra": true, "segments": [{"source": "mic", "start": 0, "end": 1, "text": "x", "lang": "en"}]}
        """#
        #expect(SessionSegments.decode(Data(newer.utf8)) == nil)
        #expect(SessionSegments.decode(Data(unknownSource.utf8)) == nil)
        #expect(SessionSegments.decode(Data(extraField.utf8))?.segments.count == 1)
    }

    @Test("A time that is not a valid span reads as nil")
    func invalidTime() {
        let negative = #"{"version": 1, "segments": [{"source": "mic", "start": -5, "end": 1, "text": "x"}]}"#
        #expect(SessionSegments.decode(Data(negative.utf8)) == nil)
    }

    @Test("Split: segments that start before the time stay left, the rest start from zero on the right")
    func partition() throws {
        let (left, right) = Self.sample.partition(at: 3)
        #expect(left?.segments.map(\.start) == [0.25, 2])
        #expect(left?.segments.map(\.end) == [3, 3], "clamped to the split time")
        #expect(right?.segments.map(\.start) == [58])
        #expect(right?.segments.map(\.end) == [61.5])
        #expect(right?.segments.first?.source == .mic)
    }

    @Test("labelAndMerge keeps the source of every segment, and sourceSegments gives the file content")
    func labelAndMergeKeepsSource() async throws {
        let labeled = try await DualSourceTranscriber.labelAndMerge(
            micSegments: [Self.segment(0, 2, " hello "), Self.segment(5, 6, "again")],
            sysSegments: [Self.segment(1, 3, "hi")],
            micURL: nil,
            timing: .init(micStartEpoch: 100, sysStartEpoch: 101),
            options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: false),
        )
        #expect(labeled.map(\.source) == [.mic, .sys, .mic])
        let file = try #require(TranscriptFormatter.sourceSegments(labeled))
        #expect(file.segments.map(\.start) == [0, 2, 5], "times on the session timeline")
        #expect(file.segments.map(\.text) == ["hello", "hi", "again"])
    }

    @Test("A segment without a source gives no file")
    func noSourceNoFile() {
        #expect(TranscriptFormatter.sourceSegments([LabeledSegment(start: 0, end: 1, speaker: "A", text: "x")]) == nil)
    }

    // MARK: - Session files

    @Test("Retention that deletes the transcript deletes segments.json too")
    func retentionRemovesSegments() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "summary".write(to: dir.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        try "[00:00 -> 00:01] You: x".write(
            to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8,
        )
        try Self.sample.encoded().write(
            to: dir.appendingPathComponent(SessionSegments.fileName), atomically: true, encoding: .utf8,
        )

        var settings = AppConfig.RetentionSettings()
        settings.deleteTranscript = true
        let names = RetentionService.filesToRemove(in: dir, settings: settings).map(\.lastPathComponent)
        #expect(names.contains(SessionSegments.fileName))
    }

    @Test("A commit without segments removes an older segments.json and keeps it in the previous version")
    func commitWithoutSegments() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try SessionManager.commitResult(
            .transcription,
            in: dir,
            files: ["transcript.txt": "a", SessionSegments.fileName: try Self.sample.encoded()],
            meta: [:],
        )
        try SessionManager.commitResult(.transcription, in: dir, files: ["transcript.txt": "b"], meta: [:])
        #expect(SessionSegments.read(dir) == nil)
        #expect(SessionSegments.read(SessionManager.previousDir(dir)) == Self.sample)

        try SessionManager.restorePrevious(.transcription, in: dir)
        #expect(SessionSegments.read(dir) == Self.sample, "restore brings the segments back with the transcript")
    }
}
