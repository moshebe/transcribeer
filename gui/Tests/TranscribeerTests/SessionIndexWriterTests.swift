import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// `SessionIndexWriter`: `index.jsonl`, `AGENTS.md` and `CLAUDE.md` in the
/// sessions folder.
struct SessionIndexWriterTests {
    /// A sessions folder in the temporary directory with two sessions.
    struct Folder {
        let root: URL

        init(sessions: Int = 2) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("transcribeer-index-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for number in 0..<sessions {
                try addSession("2026-11-0\(number + 1)-1000", name: "Meeting \(number + 1)", day: number + 1)
            }
        }

        @discardableResult
        func addSession(_ id: String, name: String, day: Int) throws -> URL {
            let folder = root.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let meta: [String: Any] = ["name": name, "startedAt": String(format: "2026-11-%02dT10:00:00.000Z", day)]
            try JSONSerialization.data(withJSONObject: meta).write(to: folder.appendingPathComponent("meta.json"))
            return folder
        }

        func url(_ name: String) -> URL { root.appendingPathComponent(name) }

        func text(_ name: String) -> String? {
            try? String(contentsOf: url(name), encoding: .utf8)
        }

        func ids() -> [String] {
            (text(SessionIndex.fileName) ?? "").split(separator: "\n").compactMap { line in
                (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? String
            }
        }

        func mode(_ name: String) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: url(name).path)[.posixPermissions] as? NSNumber)?
                .intValue
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func started(_ folder: Folder, delay: DispatchTimeInterval = .milliseconds(50)) -> SessionIndexWriter {
        let writer = SessionIndexWriter(delay: delay)
        writer.configure(sessionsDir: folder.root.path, enabled: true)
        writer.waitForQueue()
        return writer
    }

    // MARK: - Quit

    @Test("At quit, waiting changes are written, and a change saved by the quit itself is written at once")
    func quitWritesAtOnce() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let writer = started(folder, delay: .seconds(60))
        let first = try folder.addSession("2026-11-01-1000", name: "Renamed before quit", day: 1)
        writer.sessionChanged(first)
        writer.appWillTerminate()
        #expect(folder.text(SessionIndex.fileName)?.contains("Renamed before quit") == true)

        let second = try folder.addSession("2026-11-02-1000", name: "Renamed by the quit", day: 2)
        writer.sessionChanged(second)
        #expect(folder.text(SessionIndex.fileName)?.contains("Renamed by the quit") == true)
    }

    // MARK: - Start

    @Test("Start writes the index newest first, AGENTS.md and CLAUDE.md, all with mode 0600")
    func rebuildAtStart() throws {
        let folder = try Folder()
        defer { folder.remove() }
        _ = started(folder)
        #expect(folder.ids() == ["2026-11-02-1000", "2026-11-01-1000"])
        #expect(folder.text(AgentGuideFiles.agentsName) == AgentGuideFiles.agentsContent)
        #expect(folder.text(AgentGuideFiles.claudeName) == "@AGENTS.md\n")
        for name in [SessionIndex.fileName, AgentGuideFiles.agentsName, AgentGuideFiles.claudeName] {
            #expect(folder.mode(name) == 0o600, "\(name)")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.root.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }

    @Test("Start rebuilds an index that was changed by hand, and makes a wider mode 0600 again")
    func rebuildFixesHandEdits() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let stale = "{\"v\":1,\"id\":\"gone\"}\n"
        try stale.write(to: folder.url(SessionIndex.fileName), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: folder.url(SessionIndex.fileName).path,
        )
        _ = started(folder)
        #expect(folder.ids() == ["2026-11-02-1000", "2026-11-01-1000"])
        #expect(folder.mode(SessionIndex.fileName) == 0o600)
    }

    @Test("A missing sessions folder is not made; the first session writes the index")
    func missingFolder() throws {
        let folder = try Folder(sessions: 0)
        defer { folder.remove() }
        try FileManager.default.removeItem(at: folder.root)
        let writer = started(folder)
        #expect(!FileManager.default.fileExists(atPath: folder.root.path))
        let session = try folder.addSession("2026-11-05-1000", name: "First", day: 5)
        writer.sessionChanged(session)
        writer.flush()
        #expect(folder.ids() == ["2026-11-05-1000"])
        #expect(folder.text(AgentGuideFiles.agentsName) == AgentGuideFiles.agentsContent)
    }

    // MARK: - Changes

    @Test("Changes that come close together cause one write")
    func coalescedWrites() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        // The 5 changes take far less than 2 s, even on a busy machine.
        let writer = started(folder, delay: .seconds(2))
        let before = writer.writeCount
        for number in 0..<5 {
            let dir = folder.url("2026-11-01-1000")
            try JSONSerialization.data(withJSONObject: ["name": "Renamed \(number)", "startedAt": "2026-11-01T10:00:00.000Z"])
                .write(to: dir.appendingPathComponent("meta.json"))
            writer.sessionChanged(dir)
        }
        #expect(writer.writeCount == before, "wrote before the delay")
        // Returns at the write; the 60 s limit costs time only on a failure.
        for _ in 0..<6_000 where writer.writeCount == before {
            try await Task.sleep(for: .milliseconds(10))
        }
        writer.waitForQueue()
        #expect(writer.writeCount == before + 1)
        #expect(folder.text(SessionIndex.fileName)?.contains("\"title\":\"Renamed 4\"") == true)
    }

    @Test("A new session and a session outside the sessions folder")
    func newAndForeignSessions() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let other = try Folder(sessions: 1)
        defer { other.remove() }
        let writer = started(folder)
        writer.sessionChanged(try folder.addSession("2026-11-09-1000", name: "New", day: 9))
        writer.sessionChanged(other.url("2026-11-01-1000"))
        writer.flush()
        #expect(folder.ids() == ["2026-11-09-1000", "2026-11-02-1000", "2026-11-01-1000"])
        #expect(!FileManager.default.fileExists(atPath: other.url(SessionIndex.fileName).path))
    }

    @Test("A deleted session leaves the index at once, without the wait")
    func removedAtOnce() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let writer = started(folder, delay: .seconds(60))
        let dir = folder.url("2026-11-02-1000")
        try FileManager.default.removeItem(at: dir)
        writer.sessionRemoved(dir)
        writer.waitForQueue()
        #expect(folder.ids() == ["2026-11-01-1000"])
    }

    @Test("SessionManager.writeMeta updates the shared writer only when it is on for that folder")
    func writeMetaHook() throws {
        let folder = try Folder()
        defer { folder.remove() }
        // The shared writer is off in tests: writing meta adds no file.
        SessionManager.setName(folder.url("2026-11-01-1000"), "Renamed")
        SessionIndexWriter.shared.waitForQueue()
        #expect(!FileManager.default.fileExists(atPath: folder.url(SessionIndex.fileName).path))
    }

    // MARK: - AGENTS.md

    @Test("An edited AGENTS.md and a user's own CLAUDE.md are never replaced")
    func editedGuidesStay() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let edited = AgentGuideFiles.agentsContent + "\nMy own rule.\n"
        try edited.write(to: folder.url(AgentGuideFiles.agentsName), atomically: true, encoding: .utf8)
        try "Use the index.\n".write(to: folder.url(AgentGuideFiles.claudeName), atomically: true, encoding: .utf8)
        _ = started(folder)
        #expect(folder.text(AgentGuideFiles.agentsName) == edited)
        #expect(folder.text(AgentGuideFiles.claudeName) == "Use the index.\n")
    }

    @Test("An unedited AGENTS.md of an older version is replaced")
    func oldGuideReplaced() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let oldBody = "# Old guide\n"
        let old = AgentGuideFiles.markLine(for: oldBody) + "\n" + oldBody
        #expect(AgentGuideFiles.isOwnAgents(old))
        try old.write(to: folder.url(AgentGuideFiles.agentsName), atomically: true, encoding: .utf8)
        _ = started(folder)
        #expect(folder.text(AgentGuideFiles.agentsName) == AgentGuideFiles.agentsContent)
    }

    @Test("The ownership check", arguments: [
        (AgentGuideFiles.agentsContent, true),
        (AgentGuideFiles.agentsContent + " ", false),
        (AgentGuideFiles.agentsBody, false),
        ("", false),
        ("<!-- Written by Transcribeer (agents-guide 1, sha256 00). -->\n# x\n", false),
    ])
    func ownership(content: String, own: Bool) {
        #expect(AgentGuideFiles.isOwnAgents(content) == own)
    }

    // MARK: - Off

    @Test("Off removes only the files the app wrote; sessions and edited files stay")
    func offRemovesOwnFiles() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let writer = started(folder)
        writer.configure(sessionsDir: folder.root.path, enabled: false)
        writer.waitForQueue()
        for name in [SessionIndex.fileName, AgentGuideFiles.agentsName, AgentGuideFiles.claudeName] {
            #expect(!FileManager.default.fileExists(atPath: folder.url(name).path), "\(name)")
        }
        #expect(FileManager.default.fileExists(atPath: folder.url("2026-11-01-1000/meta.json").path))

        // Edited files and a foreign index stay.
        let edited = AgentGuideFiles.agentsContent + "Mine.\n"
        try edited.write(to: folder.url(AgentGuideFiles.agentsName), atomically: true, encoding: .utf8)
        try "notes\n".write(to: folder.url(SessionIndex.fileName), atomically: true, encoding: .utf8)
        try "@AGENTS.md\nMore.\n".write(to: folder.url(AgentGuideFiles.claudeName), atomically: true, encoding: .utf8)
        writer.configure(sessionsDir: folder.root.path, enabled: false)
        writer.waitForQueue()
        #expect(folder.text(AgentGuideFiles.agentsName) == edited)
        #expect(folder.text(SessionIndex.fileName) == "notes\n")
        #expect(folder.text(AgentGuideFiles.claudeName) == "@AGENTS.md\nMore.\n")

        // Changes while off write nothing.
        writer.sessionChanged(folder.url("2026-11-01-1000"))
        writer.flush()
        #expect(folder.text(SessionIndex.fileName) == "notes\n")
    }

    @Test("The config key round-trips and is on by default")
    func configKey() throws {
        #expect(AppConfig().integrations.agentIndexEnabled)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: path) }
        var config = AppConfig()
        config.integrations.agentIndexEnabled = false
        ConfigManager.save(config, to: path)
        #expect(ConfigManager.load(from: path).integrations.agentIndexEnabled == false)
    }

    // MARK: - Readers

    @Test("Every reader of the sessions folder skips the index files")
    func readersSkipFiles() throws {
        let folder = try Folder()
        defer { folder.remove() }
        _ = started(folder)
        let sessionsDir = folder.root.path
        #expect(SessionManager.listSessions(sessionsDir: sessionsDir).count == 2)
        #expect(SessionStore(root: folder.root).list().count == 2)
        #expect(RecordingRecovery.candidates(sessionsDir: sessionsDir, minAge: 0).isEmpty)
        SessionManager.applyTagRules(sessionsDir: sessionsDir, rules: TagRules())
        // With a transcript no session is abandoned, so nothing goes to the Trash.
        for id in folder.ids() {
            try "[00:00 -> 00:01] Them: Hello.\n".write(
                to: folder.url(id).appendingPathComponent("transcript.txt"),
                atomically: true,
                encoding: .utf8,
            )
        }
        SessionManager.gcAbandonedSessions(sessionsDir: sessionsDir, now: Date().addingTimeInterval(3_600), minAge: 0)
        for name in [SessionIndex.fileName, AgentGuideFiles.agentsName, AgentGuideFiles.claudeName] {
            #expect(FileManager.default.fileExists(atPath: folder.url(name).path), "\(name)")
        }
    }
}
