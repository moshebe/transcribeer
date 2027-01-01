import Foundation
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

/// The History row cache must never show an old row: a change made by hand,
/// an added or deleted folder, and a pipeline result all show on the next read.
@Suite(.serialized)
struct SessionListCacheTests {
    private let root: URL
    private let cache = SessionListCache()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("list-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - Tests

    @Test func readsEveryFolderNewestFirst() throws {
        try makeSession("a", name: "Older", startedAt: 1_000)
        try makeSession("b", name: "Newer", startedAt: 2_000)
        #expect(cache.load(sessionsDir: root.path).sessions.map(\.name) == ["Newer", "Older"])
    }

    @Test func showsMetaEditedInPlace() throws {
        let dir = try makeSession("a", name: "Plan")
        _ = cache.load(sessionsDir: root.path)
        // Same size, written in place (not atomic): only the date tells.
        let meta = dir.appendingPathComponent("meta.json")
        let text = try String(contentsOf: meta, encoding: .utf8).replacingOccurrences(of: "Plan", with: "Talk")
        let handle = try FileHandle(forWritingTo: meta)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        let later = Date(timeIntervalSinceNow: 60)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: meta.path)
        #expect(cache.load(sessionsDir: root.path).sessions.map(\.name) == ["Talk"])
    }

    @Test func showsMetaWrittenAtomically() throws {
        let dir = try makeSession("a", name: "Plan")
        _ = cache.load(sessionsDir: root.path)
        SessionManager.setName(dir, "Budget")
        #expect(cache.load(sessionsDir: root.path).sessions.map(\.name) == ["Budget"])
    }

    @Test func showsAddedAndDeletedFolders() throws {
        let first = try makeSession("a", name: "One", startedAt: 1_000)
        _ = cache.load(sessionsDir: root.path)
        try makeSession("b", name: "Two", startedAt: 2_000)
        #expect(cache.load(sessionsDir: root.path).sessions.map(\.name) == ["Two", "One"])
        try FileManager.default.removeItem(at: first)
        #expect(cache.load(sessionsDir: root.path).sessions.map(\.name) == ["Two"])
        #expect(cache.row(first) == nil)
    }

    @Test func showsPipelineResults() throws {
        let dir = try makeSession("a", name: "Plan")
        let before = try #require(cache.load(sessionsDir: root.path).sessions.first)
        #expect(!before.hasTranscript && !before.hasSummary && before.snippet.isEmpty)
        try "[0:00 -> 0:02] Speaker 1: Hello there.".write(
            to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8,
        )
        try "## Summary\n\nThe team met.".write(
            to: dir.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8,
        )
        let after = try #require(cache.load(sessionsDir: root.path).sessions.first)
        #expect(after.hasTranscript && after.hasSummary)
        #expect(after.snippet == "The team met.")
    }

    @Test func showsNewAudioLength() throws {
        let dir = try makeSession("a", name: "Plan")
        let audio = dir.appendingPathComponent("audio.m4a")
        try AudioFixtures.writeTone(to: audio, seconds: 2)
        #expect(cache.load(sessionsDir: root.path).sessions.first?.duration == "0:02")
        try FileManager.default.removeItem(at: audio)
        try AudioFixtures.writeTone(to: audio, seconds: 5)
        #expect(cache.load(sessionsDir: root.path).sessions.first?.duration == "0:05")
        #expect(cache.row(dir)?.duration == "0:05")
    }

    @Test func oneRowReadsOneFolderAgain() throws {
        let dir = try makeSession("a", name: "Plan")
        _ = cache.load(sessionsDir: root.path)
        SessionManager.setName(dir, "Review")
        #expect(cache.row(dir)?.name == "Review")
    }

    @Test func listsFoldersTheTagRulesWouldChange() throws {
        let rules = TagRules(words: ["interview": ["interview"]])
        let match = try makeSession("a", name: "Interview with a new hire")
        try makeSession("b", name: "Weekly sync")
        let waiting = root.appendingPathComponent("c")
        try FileManager.default.createDirectory(at: waiting, withIntermediateDirectories: true)

        #expect(cache.load(sessionsDir: root.path, rules: rules).needTagRules.map(\.path) == [match.path])
        SessionManager.applyTagRules(match, rules: rules)
        let after = cache.load(sessionsDir: root.path, rules: rules)
        #expect(after.needTagRules.isEmpty)
        #expect(after.sessions.first { $0.id == match.path }?.tags == ["interview"])
    }

    @Test func checksAgainWhenTheRulesChange() throws {
        let dir = try makeSession("a", name: "Budget check")
        #expect(cache.load(sessionsDir: root.path, rules: TagRules(words: [:])).needTagRules.isEmpty)
        let rules = TagRules(words: ["money": ["budget"]])
        #expect(cache.load(sessionsDir: root.path, rules: rules).needTagRules.map(\.path) == [dir.path])
    }

    @Test func listSessionsMatchesAFreshRead() throws {
        let dir = try makeSession("a", name: "Plan")
        #expect(SessionManager.listSessions(sessionsDir: root.path).map(\.id) == [dir.path])
        #expect(SessionManager.listSessions(sessionsDir: root.path).first?.name == SessionManager.sessionRow(dir).name)
    }

    @Test func stampSeesEachRowFile() throws {
        let dir = try makeSession("a", name: "Plan")
        let before = SessionFolders.stamp(of: dir)
        try "One line.".write(to: dir.appendingPathComponent("description.txt"), atomically: true, encoding: .utf8)
        #expect(SessionFolders.stamp(of: dir) != before)
        #expect(SessionFolders.stamp(of: root.appendingPathComponent("missing")) == nil)
    }

    // MARK: - Fixtures

    @discardableResult
    private func makeSession(_ folder: String, name: String, startedAt: TimeInterval = 1_000) throws -> URL {
        let dir = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta: [String: Any] = [
            "name": name,
            "startedAt": SessionFiles.isoFormatter.string(from: Date(timeIntervalSince1970: startedAt)),
        ]
        try JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent("meta.json"))
        return dir
    }
}
