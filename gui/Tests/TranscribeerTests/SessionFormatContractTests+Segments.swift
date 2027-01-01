import Foundation
import Testing
import TranscribeerCore
import TranscribeerSessions
@testable import TranscribeerApp

/// Contract for `segments.json` (pinned in `v0.4-speakers`): the reader
/// still loads the pinned file, and the writer still produces it.
extension SessionFormatContractTests {
    @Test("A v0.4 session loads its segments.json")
    func segmentsFileLoads() throws {
        let session = try Self.copySession(Self.speakers)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let file = try #require(SessionSegments.read(session))
        #expect(file.version == 1)
        #expect(file.segments.count == 4)
        #expect(file.segments.allSatisfy { $0.source == .mic })
        #expect(file.segments.map(\.start) == [0, 2.5, 4.75, 9.5])
        #expect(TranscriptFormatter.parse(SessionManager.sessionDetail(session).transcript).map(\.speaker)
            == ["Speaker 0", "Speaker 1", "Speaker 0"])
    }

    @Test("The current writers produce the pinned segments.json and transcript.txt of v0.4")
    func writersMatchPinnedSegments() async throws {
        let pinned = E2EPaths.sessions.appendingPathComponent(Self.speakers)
        let mic = [
            TranscribeerCore.TranscriptSegment(start: 0, end: 2.5, text: "Let's look at the plan"),
            TranscribeerCore.TranscriptSegment(start: 2.5, end: 4.75, text: "for the new office."),
            TranscribeerCore.TranscriptSegment(start: 4.75, end: 9.5, text: "I have the floor plans here."),
            TranscribeerCore.TranscriptSegment(start: 9.5, end: 12.25, text: "Great, show us the second floor."),
        ]
        let labeled = try await DualSourceTranscriber.labelAndMerge(
            micSegments: mic,
            sysSegments: nil,
            micURL: URL(fileURLWithPath: "/tmp/audio.mic.caf"),
            timing: .init(micStartEpoch: nil, sysStartEpoch: nil),
            options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: true),
        ) { _, _ in
            [
                DiarSegment(start: 0, end: 4.75, speaker: "Speaker 0"),
                DiarSegment(start: 4.75, end: 9.5, speaker: "Speaker 1"),
                DiarSegment(start: 9.5, end: 12.25, speaker: "Speaker 0"),
            ]
        }
        let result = TranscriptResult(labeled)

        let pinnedTranscript = try String(contentsOf: pinned.appendingPathComponent("transcript.txt"), encoding: .utf8)
        #expect(result.text == pinnedTranscript)
        let written = FileManager.default.temporaryDirectory
            .appendingPathComponent("segments-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: written) }
        try #require(result.segments).encoded().write(to: written, atomically: true, encoding: .utf8)
        #expect(try Self.json(written) == Self.json(pinned.appendingPathComponent(SessionSegments.fileName)))
    }

    @Test("The MCP reader ignores segments.json and applies speaker_names to transcript.txt")
    func mcpReaderAppliesNames() throws {
        let session = try Self.copySession(Self.speakers)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let store = SessionStore(root: session.deletingLastPathComponent())
        let record = try store.session(id: Self.speakers)
        #expect(record.speakerNames.byLabel == ["Speaker 0": "Noa", "Speaker 1": "Eli"])
        let lines = TranscriptParser.parse(store.transcript(of: record) ?? "")
        #expect(lines.map(\.speaker) == ["Noa", "Eli", "Noa"])
        let onDisk = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        #expect(onDisk.hasPrefix("[00:00 -> 00:04] Speaker 0:"), "transcript.txt keeps its labels")
    }
}
