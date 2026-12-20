import Foundation
import Testing
import TranscribeerSessions

/// The session reader the MCP server uses, on the pinned session folders
/// (`tests/e2e/sessions`) and on folders that try to leave the sessions root.
struct SessionStoreTests {
    static func date(_ iso: String) -> Date? {
        SessionFiles.isoFormatter.date(from: iso)
    }

    // MARK: - Pinned sessions

    @Test("A v0.3 session reads with every field the tools return")
    func currentSession() throws {
        let store = SessionStore(root: PinnedSessions.folder)
        let record = try store.session(id: PinnedSessions.current)
        #expect(record.title == "Budget review")
        #expect(!record.isUntitled)
        #expect(record.start == Self.date("2026-11-02T10:00:12.500Z"))
        #expect(record.end == Self.date("2026-11-02T10:28:41.250Z"))
        #expect(record.language == "auto")
        #expect(record.notes == "Bring the Q4 numbers.")
        #expect(record.description?.hasPrefix("The team reviewed the next quarter's budget") == true)
        #expect(record.hasTranscript && record.hasSummary)
        #expect(record.participantNames == ["Dana Levi", "Alex Kim"])
        #expect(record.participants.first?.isHost == true)
        #expect(record.calendarTitle == "Budget review")
        #expect(record.calendarOrganizer == "dana@example.com")
        #expect(record.calendarAttendees.map(\.email) == ["dana@example.com", "sam@example.com"])
        #expect(record.calendarAttendees.last?.name == nil)
        #expect(store.summary(of: record)?.hasPrefix("## Overview") == true)
        let transcript = try #require(store.transcript(of: record))
        #expect(TranscriptParser.parse(transcript).map(\.speaker) == ["You", "Them", "You", "Them"])
    }

    @Test("Without audio, the duration comes from the recording window")
    func durationWithoutAudio() throws {
        let store = SessionStore(root: PinnedSessions.folder)
        let record = try store.session(id: PinnedSessions.current)
        let duration = try #require(store.durationSeconds(of: record))
        #expect(abs(duration - 1_708.75) < 0.001)
    }

    @Test("Without a recording window, the duration comes from transcription_meta")
    func durationFromTranscriptionMeta() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("imported", meta: ["transcription_meta": ["audio_seconds": 95.5]])
        let store = SessionStore(root: temp.root)
        #expect(try store.durationSeconds(of: store.session(id: "imported")) == 95.5)
    }

    @Test("A Python-era session reads: name, notes, no times, no participants")
    func pythonSession() throws {
        let store = SessionStore(root: PinnedSessions.folder)
        let record = try store.session(id: PinnedSessions.python)
        #expect(record.title == "פגישת צוות")
        #expect(record.notes == "סיכום שבועי")
        #expect(record.end == nil)
        #expect(record.participantNames.isEmpty)
        #expect(record.hasTranscript && record.hasSummary)
        #expect(store.durationSeconds(of: record) == nil)
    }

    @Test("A folder without meta.json lists with its folder name as the title")
    func untitledSession() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        try FileManager.default.createDirectory(
            at: temp.root.appendingPathComponent("2026-12-01-0900"),
            withIntermediateDirectories: true,
        )
        let record = try #require(SessionStore(root: temp.root).list().first)
        #expect(record.title == "2026-12-01-0900")
        #expect(record.isUntitled)
        #expect(!record.hasTranscript && !record.hasSummary)
    }

    @Test("list() returns every session folder, newest first, and skips files and hidden folders")
    func listOrder() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("old", meta: ["startedAt": "2026-01-01T09:00:00.000Z"])
        try temp.addSession("new", meta: ["startedAt": "2026-03-01T09:00:00Z"])
        try temp.addSession(".hidden", meta: ["startedAt": "2026-04-01T09:00:00.000Z"])
        try "x".write(to: temp.root.appendingPathComponent("stray.txt"), atomically: true, encoding: .utf8)
        #expect(SessionStore(root: temp.root).list().map(\.id) == ["new", "old"])
    }

    @Test("A missing sessions folder lists nothing")
    func missingRoot() {
        let store = SessionStore(root: URL(fileURLWithPath: "/nonexistent/transcribeer-\(UUID().uuidString)"))
        #expect(store.list().isEmpty)
    }

    // MARK: - Ids and paths

    @Test(
        "Ids that are not one visible folder name are rejected",
        arguments: ["", ".", "..", "../v0.1-python", "a/b", "/etc", ".hidden", "x\0y", "v0.3-two-source/../.."],
    )
    func invalidIDs(id: String) {
        let store = SessionStore(root: PinnedSessions.folder)
        #expect(throws: SessionStore.LookupError.invalidID(id)) { try store.session(id: id) }
    }

    @Test("An unknown id is not found")
    func unknownID() {
        let store = SessionStore(root: PinnedSessions.folder)
        #expect(throws: SessionStore.LookupError.notFound("nope")) { try store.session(id: "nope") }
    }

    @Test("A session folder that is a symlink to outside the sessions folder is not readable")
    func symlinkedFolderEscape() throws {
        let temp = try TempSessions()
        let outside = try TempSessions()
        defer {
            temp.remove()
            outside.remove()
        }
        try outside.addSession("secret", meta: ["name": "Secret"], files: ["transcript.txt": "secret"])
        try FileManager.default.createSymbolicLink(
            at: temp.root.appendingPathComponent("escape"),
            withDestinationURL: outside.root.appendingPathComponent("secret"),
        )
        let store = SessionStore(root: temp.root)
        #expect(throws: SessionStore.LookupError.notFound("escape")) { try store.session(id: "escape") }
        #expect(store.list().isEmpty)
    }

    @Test("A transcript or meta.json that is a symlink to outside its session is not read")
    func symlinkedFileEscape() throws {
        let temp = try TempSessions()
        let outside = try TempSessions()
        defer {
            temp.remove()
            outside.remove()
        }
        let secret = try outside.addSession("secret", meta: ["name": "Secret"], files: ["transcript.txt": "secret"])
        let folder = temp.root.appendingPathComponent("meeting", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["transcript.txt", "meta.json"] {
            try FileManager.default.createSymbolicLink(
                at: folder.appendingPathComponent(name),
                withDestinationURL: secret.appendingPathComponent(name),
            )
        }
        let store = SessionStore(root: temp.root)
        let record = try store.session(id: "meeting")
        #expect(record.title == "meeting", "meta.json outside the session is ignored")
        #expect(!record.hasTranscript)
        #expect(store.transcript(of: record) == nil)
    }

    @Test("A sessions folder reached through a symlink still works")
    func symlinkedRoot() throws {
        let temp = try TempSessions.withPinnedSessions()
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("transcribeer-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temp.root)
        defer {
            temp.remove()
            try? FileManager.default.removeItem(at: link)
        }
        let store = SessionStore(root: link)
        #expect(Set(store.list().map(\.id)) == [PinnedSessions.current, PinnedSessions.python])
        #expect(try store.session(id: PinnedSessions.current).title == "Budget review")
    }
}
