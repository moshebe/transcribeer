import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Tags written to session folders, the rules sweep and the Trash restore.
struct SessionTagStorageTests {
    static func makeSessionsDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-tags-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func addSession(_ name: String, in dir: URL, meta: [String: Any]) throws -> URL {
        let session = dir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: meta)
        try data.write(to: session.appendingPathComponent("meta.json"))
        return session
    }

    @Test("Add and remove a tag on several sessions; other fields stay")
    func addAndRemove() throws {
        let dir = try Self.makeSessionsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try Self.addSession("a", in: dir, meta: ["name": "A", "notes": "keep", "tags": ["weekly"]])
        let second = try Self.addSession("b", in: dir, meta: ["name": "B"])

        SessionManager.addTag("Customer", to: [first, second])
        #expect(SessionManager.tags(first).tags == ["weekly", "Customer"])
        #expect(SessionManager.tags(second).tags == ["Customer"])

        SessionManager.removeTag("weekly", from: [first, second])
        let meta = SessionManager.readMeta(first)
        #expect(meta["tags"] as? [String] == ["Customer"])
        #expect(meta["removed_tags"] as? [String] == ["weekly"])
        #expect(meta["notes"] as? String == "keep")
        #expect(SessionManager.readMeta(second)["removed_tags"] as? [String] == ["weekly"])
    }

    @Test("The sweep tags by rule, skips sessions in use and folders without meta.json")
    func sweep() throws {
        let dir = try Self.makeSessionsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let interview = try Self.addSession("a", in: dir, meta: ["name": "Interview: designer"])
        let busy = try Self.addSession("b", in: dir, meta: ["name": "Customer call"])
        let removed = try Self.addSession("c", in: dir, meta: ["name": "Daily", "removed_tags": ["Team sync"]])
        let empty = dir.appendingPathComponent("d", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

        let changed = SessionManager.applyTagRules(sessionsDir: dir.path, rules: TagRules()) { folder in
            folder.lastPathComponent == "b"
        }
        #expect(changed == 1)
        #expect(SessionManager.tags(interview).tags == ["Interview"])
        #expect(SessionManager.tags(interview).source(of: "Interview") == .rule)
        #expect(SessionManager.tags(busy).isEmpty)
        #expect(SessionManager.tags(removed).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: empty.appendingPathComponent("meta.json").path))

        // A second sweep changes nothing.
        #expect(SessionManager.applyTagRules(sessionsDir: dir.path, rules: TagRules()) == 1)
        #expect(SessionManager.applyTagRules(sessionsDir: dir.path, rules: TagRules()) == 0)
    }

    @Test("A rename that no longer fits takes the rule tag away, not the user's tag")
    func ruleFollowsTitle() throws {
        let dir = try Self.makeSessionsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try Self.addSession("a", in: dir, meta: ["name": "Customer call", "tags": ["hiring"]])
        SessionManager.applyTagRules(session, rules: TagRules())
        #expect(SessionManager.tags(session).tags == ["hiring", "Customer"])
        SessionManager.setName(session, "Planning")
        SessionManager.applyTagRules(session, rules: TagRules())
        #expect(SessionManager.tags(session).tags == ["hiring"])
    }

    // MARK: - Trash

    @Test("Restore puts a folder back, and refuses when its place is taken")
    func restore() throws {
        let dir = try Self.makeSessionsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A stand-in for the Trash, so the test never touches the real one.
        let trash = dir.appendingPathComponent(".fake-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let original = try Self.addSession("a", in: dir, meta: ["name": "A"])
        let trashed = trash.appendingPathComponent("a")
        try FileManager.default.moveItem(at: original, to: trashed)
        let item = TrashedSession(original: original, trashed: trashed, name: "A")

        #expect(SessionTrash.restore([item]).isEmpty)
        #expect(SessionManager.displayName(original) == "A")

        try FileManager.default.moveItem(at: original, to: trashed)
        _ = try Self.addSession("a", in: dir, meta: ["name": "New"])
        #expect(SessionTrash.restore([item]) == ["A"])
        #expect(SessionManager.displayName(original) == "New")
        #expect(FileManager.default.fileExists(atPath: trashed.path))
    }

    @Test("Trash toast texts")
    func trashMessages() {
        let one = TrashedSession(
            original: URL(fileURLWithPath: "/a"),
            trashed: URL(fileURLWithPath: "/t/a"),
            name: "פגישה",
        )
        #expect(SessionTrash.movedMessage([one]) == "\u{201C}פגישה\u{201D} moved to Trash")
        #expect(SessionTrash.movedMessage([one, one]) == "2 meetings moved to Trash")
        #expect(SessionTrash.restoredMessage(restored: 1, failed: []) == "Meeting restored.")
        #expect(SessionTrash.restoredMessage(restored: 0, failed: ["A"]).contains("A"))
    }
}
