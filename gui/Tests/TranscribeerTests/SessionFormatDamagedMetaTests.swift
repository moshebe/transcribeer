import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// A damaged `meta.json` must not be replaced by a file with one key.
/// Works on copies of the pinned sessions; the pinned files stay as they are.
@MainActor
struct SessionFormatDamagedMetaTests {
    private let fm = FileManager.default

    private func damagedCopy() throws -> (session: URL, damaged: Data) {
        let session = try SessionFormatContractTests.copySession(SessionFormatContractTests.current)
        let meta = session.appendingPathComponent("meta.json")
        let original = try Data(contentsOf: meta)
        // A write cut off half way, as after a crash or a full disk.
        let damaged = original.prefix(original.count / 2)
        try damaged.write(to: meta)
        return (session, Data(damaged))
    }

    private func backups(in session: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: session, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("meta.damaged-") && $0.pathExtension == "json" }
    }

    @Test("Readers stay lenient: a damaged meta.json still lists the session")
    func readersLenient() throws {
        let (session, _) = try damagedCopy()
        defer { try? fm.removeItem(at: session.deletingLastPathComponent()) }
        #expect(SessionFiles.readMeta(session).isEmpty)
        #expect(SessionManager.sessionDetail(session).name.isEmpty)
        #expect(try backups(in: session).isEmpty, "reading never writes a copy")
    }

    @Test("The first write over a damaged meta.json keeps a copy of it", arguments: [
        "setName", "setNotes", "recordFailure",
    ])
    func firstWriteKeepsCopy(writer: String) throws {
        let (session, damaged) = try damagedCopy()
        defer { try? fm.removeItem(at: session.deletingLastPathComponent()) }

        switch writer {
        case "setName": SessionManager.setName(session, "Renamed")
        case "setNotes": SessionManager.setNotes(session, "note")
        default: SessionManager.recordFailure(session, SessionFailure(stage: .transcription, message: "x"))
        }

        let copies = try backups(in: session)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: try #require(copies.first)) == damaged)
        #expect(!SessionFiles.readMeta(session).isEmpty, "the writer still saves its key")
    }

    @Test("A later write does not make a second copy")
    func onlyOnce() throws {
        let (session, _) = try damagedCopy()
        defer { try? fm.removeItem(at: session.deletingLastPathComponent()) }
        SessionManager.setName(session, "Renamed")
        SessionManager.setNotes(session, "note")
        #expect(try backups(in: session).count == 1)
    }

    @Test("A good or missing meta.json gets no copy")
    func noCopyWhenReadable() throws {
        let session = try SessionFormatContractTests.copySession(SessionFormatContractTests.current)
        defer { try? fm.removeItem(at: session.deletingLastPathComponent()) }
        SessionManager.setNotes(session, "note")
        try fm.removeItem(at: session.appendingPathComponent("meta.json"))
        SessionManager.setNotes(session, "again")
        #expect(try backups(in: session).isEmpty)
    }
}
