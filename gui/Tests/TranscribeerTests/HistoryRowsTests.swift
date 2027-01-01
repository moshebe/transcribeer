import Foundation
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

/// A slow full read must never put back a row that an edit already changed.
struct HistoryRowsTests {
    @Test func readWithNoEditIsApplied() {
        var rows = HistoryRows()
        let token = rows.startRead()
        #expect(rows.outcome(of: token) == .apply)
        #expect(!rows.loaded)
        rows.apply([])
        #expect(rows.loaded)
    }

    @Test func olderReadIsDropped() {
        var rows = HistoryRows()
        let first = rows.startRead()
        let second = rows.startRead()
        #expect(rows.outcome(of: first) == .drop)
        #expect(rows.outcome(of: second) == .apply)
    }

    @Test func readThatAnEditPassedIsReadAgain() throws {
        let dir = try Self.makeSession(name: "Plan")
        var rows = HistoryRows()
        let token = rows.startRead()
        let staleRead = SessionListCache().load(sessionsDir: dir.deletingLastPathComponent().path).sessions
        SessionManager.setName(dir, "Budget")
        rows.replaceRows([dir])
        #expect(rows.sessions.map(\.name) == ["Budget"])
        #expect(rows.outcome(of: token) == .readAgain)
        #expect(staleRead.map(\.name) == ["Plan"])
    }

    @Test func replaceRowsAddsUpdatesAndRemoves() throws {
        let dir = try Self.makeSession(name: "Plan")
        var rows = HistoryRows()
        rows.replaceRows([dir])
        #expect(rows.sessions.map(\.id) == [dir.path])
        let revision = rows.revision
        try FileManager.default.removeItem(at: dir)
        rows.replaceRows([dir])
        #expect(rows.sessions.isEmpty)
        #expect(rows.revision == revision + 1)
    }

    @Test func applyReadsChangedFoldersAgain() throws {
        let dir = try Self.makeSession(name: "Plan")
        var rows = HistoryRows()
        let read = SessionListCache().load(sessionsDir: dir.deletingLastPathComponent().path).sessions
        SessionManager.setName(dir, "Review")
        rows.apply(read, changed: [dir])
        #expect(rows.sessions.map(\.name) == ["Review"])
    }

    private static func makeSession(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-rows-\(UUID().uuidString)")
            .appendingPathComponent("a")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["name": name]).write(to: dir.appendingPathComponent("meta.json"))
        return dir
    }
}

extension HistoryRowsTests {
    @Test func replacedRowKeepsTheOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("history-order-\(UUID().uuidString)")
        var dirs: [URL] = []
        for (index, start) in [3_000.0, 1_000, 2_000].enumerated() {
            let dir = root.appendingPathComponent("s\(index)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let meta: [String: Any] = [
                "name": "Meeting \(index)",
                "startedAt": SessionFiles.isoFormatter.string(from: Date(timeIntervalSince1970: start)),
            ]
            try JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent("meta.json"))
            dirs.append(dir)
        }
        var rows = HistoryRows()
        rows.apply(SessionListCache().load(sessionsDir: root.path).sessions)
        SessionManager.setRecordingTimes(dirs[1], startedAt: Date(timeIntervalSince1970: 4_000), endedAt: nil)
        rows.replaceRows([dirs[1]])
        #expect(rows.sessions.map(\.name) == ["Meeting 1", "Meeting 0", "Meeting 2"])
    }
}
