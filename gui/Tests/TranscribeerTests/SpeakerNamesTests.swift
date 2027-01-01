import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Speaker names: saved in meta.json, applied in every reader, never written
/// into transcript.txt.
@MainActor
struct SpeakerNamesTests {
    static let transcript = """
    [00:00 -> 00:04] Speaker 0: Let's start: the plan.
    wrapped part
    [00:04 -> 00:09] Them: Sounds good.
    [01:00:00 -> 01:00:04] Speaker 1: Bye.
    """

    @Test("apply renames labels only; text, times and other lines stay")
    func applyToText() {
        let names = SpeakerNames(["Speaker 0": "Noa", "Them": "Eli"])
        #expect(names.apply(to: Self.transcript) == """
        [00:00 -> 00:04] Noa: Let's start: the plan.
        wrapped part
        [00:04 -> 00:09] Eli: Sounds good.
        [01:00:00 -> 01:00:04] Speaker 1: Bye.
        """)
        let lines = names.apply(to: TranscriptParser.parse(Self.transcript))
        #expect(lines.map(\.speaker) == ["Noa", "Eli", "Speaker 1"])
    }

    private func lines(_ items: [(Double, Double, String)]) -> [TranscriptLine] {
        items.enumerated().map { TranscriptLine(id: $0, start: $1.0, end: $1.1, speaker: $1.2, text: "text") }
    }

    @Test("A name follows its voice when a new labelling swaps the numbers")
    func namesFollowTheVoice() {
        let names = SpeakerNames(["Speaker 0": "Dana", "Speaker 1": "Alex", "Them": "Noa", "You": "Sam"])
        let old = lines([(0, 50, "Speaker 0"), (50, 90, "Speaker 1"), (90, 100, "Them"), (100, 110, "You")])
        let swapped = lines([(0, 48, "Speaker 1"), (48, 90, "Speaker 0"), (90, 100, "Them")])
        let expected = ["Speaker 1": "Dana", "Speaker 0": "Alex", "Them": "Noa"]
        #expect(names.carried(from: old, to: swapped).byLabel == expected)
    }

    @Test("A name is dropped when no new label is clearly the same voice")
    func unclearVoiceLosesItsName() {
        let names = SpeakerNames(["Speaker 0": "Dana"])
        let old = lines([(0, 100, "Speaker 0")])
        #expect(names.carried(from: old, to: lines([(0, 50, "Speaker 0"), (50, 100, "Speaker 1")])).isEmpty)
        #expect(names.carried(from: old, to: lines([(0, 100, "You")])).isEmpty)
        #expect(names.carried(from: [], to: old).isEmpty)
    }

    @Test("Undo of a name does nothing after the transcript changed, so a name never moves to another voice")
    @MainActor
    func undoAfterNewTranscript() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        var transcript = "first"
        var saved: [SpeakerNames] = []
        func rename(_ label: String, _ name: String, in current: SpeakerNames) {
            undo.beginUndoGrouping()
            let store = SpeakerNamesUndo.Store(
                undoManager: undo,
                transcript: { transcript },
                save: { saved.append($0) },
            )
            SpeakerNamesUndo.rename(label, to: name, in: current, store: store)
            undo.endUndoGrouping()
        }
        rename("Speaker 0", "Dana", in: SpeakerNames())
        undo.undo()
        #expect(saved.map(\.byLabel) == [["Speaker 0": "Dana"], [:]])

        rename("Speaker 0", "Dana", in: SpeakerNames())
        transcript = "second"
        undo.undo()
        #expect(saved.count == 3, "the undo did not save")
    }

    @Test("Two labels can get the same name")
    func sameName() {
        let names = SpeakerNames(["Speaker 0": "Noa", "Speaker 1": "Noa"])
        #expect(TranscriptParser.parse(names.apply(to: Self.transcript)).map(\.speaker) == ["Noa", "Them", "Noa"])
    }

    @Test("A name is one line without colon or brackets; an empty name removes it")
    func clean() {
        #expect(SpeakerNames.clean("  Dana\nLevi: PM ") == "Dana Levi PM")
        #expect(SpeakerNames.clean("[x]") == "(x)")
        #expect(SpeakerNames.clean("   ") == nil)
        var names = SpeakerNames(["Speaker 0": "Noa"])
        names.set("", for: "Speaker 0")
        #expect(names.isEmpty)
        names.set("Speaker 1", for: "Speaker 1")
        #expect(names.isEmpty, "a name equal to its label is no name")
    }

    @Test("Saved in meta.json; transcript.txt keeps its labels; copy and exports get the names")
    func savedInMeta() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.transcript.write(to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try Data(#"{"name": "Plan", "extra": 1}"#.utf8).write(to: dir.appendingPathComponent("meta.json"))
        var config = AppConfig()
        config.integrations.exportFormats = ["vtt"]

        PipelineRunner().setSpeakerNames(SpeakerNames(["Speaker 0": "Noa"]), session: dir, config: config)

        let meta = SessionManager.readMeta(dir)
        #expect(meta["speaker_names"] as? [String: String] == ["Speaker 0": "Noa"])
        #expect(meta["extra"] as? Int == 1, "other fields stay")
        let onDisk = try String(contentsOf: dir.appendingPathComponent("transcript.txt"), encoding: .utf8)
        #expect(onDisk == Self.transcript)
        #expect(SessionManager.sessionDetail(dir).namedTranscript.contains("Noa: Let's start"))
        let vtt = try String(contentsOf: dir.appendingPathComponent("transcript.vtt"), encoding: .utf8)
        #expect(vtt.contains("Noa"))

        let store = SessionStore(root: dir.deletingLastPathComponent())
        let record = try store.session(id: dir.lastPathComponent)
        #expect(store.transcript(of: record)?.contains("Noa: Let's start") == true, "the MCP server gets the names")
    }

    @Test("The people of a session: participants, then calendar invitees, without duplicates")
    func people() {
        let seen = ["firstSeenAt": "2026-11-02T10:00:00.000Z", "lastSeenAt": "2026-11-02T10:30:00.000Z"]
        let participants = ["Noa Bar", "Eli Tal"].map { seen.merging(["name": $0]) { old, _ in old } }
        let meta: [String: Any] = [
            "participants": participants,
            "calendar_event": ["attendees": [["name": "eli tal"], ["name": "Sam Ron"], ["email": "x@example.com"]]],
        ]
        #expect(SessionManager.people(in: meta) == ["Noa Bar", "Eli Tal", "Sam Ron"])
    }

    @Test("Names are in the transcription stage: Restore Previous swaps them with the transcript")
    func namesFollowRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try SessionManager.commitResult(.transcription, in: dir, files: ["transcript.txt": Self.transcript], meta: [:])
        SessionManager.setSpeakerNames(dir, SpeakerNames(["Speaker 0": "Noa"]))
        try SessionManager.commitResult(
            .transcription, in: dir, files: ["transcript.txt": Self.transcript], meta: ["speaker_names": nil],
        )
        #expect(SessionManager.speakerNames(dir).isEmpty)
        try SessionManager.restorePrevious(.transcription, in: dir)
        #expect(SessionManager.speakerNames(dir).byLabel == ["Speaker 0": "Noa"])
    }

    @Test("History search finds a meeting by a speaker name")
    func searchFindsName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("2026-11-20-0900")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.transcript.write(to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try Data(#"{"speaker_names": {"Speaker 0": "Noa"}}"#.utf8).write(to: dir.appendingPathComponent("meta.json"))
        let target = HistorySearchTarget(id: dir.path, path: dir)
        let hits = try await HistorySearchService().search(query: "Noa", in: [target])
        #expect(hits[dir.path] != nil)
    }
}
