import Foundation
import Testing
@testable import TranscribeerApp

/// `commitResult` and `restorePrevious` are all or nothing: an I/O error at
/// any step leaves the session folder as it was.
@MainActor
struct SessionResultTransactionTests {
    struct InjectedFailure: Error {}

    /// Where the injected failure hits.
    enum Fault: String, CaseIterable {
        /// Writing the new `meta.json` (the last step).
        case metaWrite
        /// Writing the stage's meta file in `previous/`.
        case previousMetaWrite
        /// Moving the new or restored `summary.md` into the session root.
        case resultMove
        /// Moving the current `summary.md` into `previous/` (or out of the root).
        case currentMove

        func ops(session: URL) -> SessionFileOps {
            let root = session.standardizedFileURL.path
            let live = SessionFileOps.live
            let fault = self
            return SessionFileOps(
                move: { source, dest in
                    let toRoot = dest.lastPathComponent == "summary.md"
                        && dest.deletingLastPathComponent().standardizedFileURL.path == root
                    let fromRoot = source.lastPathComponent == "summary.md"
                        && source.deletingLastPathComponent().standardizedFileURL.path == root
                    if fault == .resultMove, toRoot { throw InjectedFailure() }
                    if fault == .currentMove, fromRoot { throw InjectedFailure() }
                    try live.move(source, dest)
                },
                write: { data, dest in
                    if fault == .metaWrite, dest.lastPathComponent == "meta.json" { throw InjectedFailure() }
                    if fault == .previousMetaWrite, dest.lastPathComponent == "summarization.json" {
                        throw InjectedFailure()
                    }
                    try live.write(data, dest)
                },
            )
        }
    }

    /// A session with summary S2 (model m2) and previous summary S1 (model m1).
    static func makeSession() throws -> URL {
        let sessionsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-txn-\(UUID().uuidString)", isDirectory: true)
        let session = sessionsDir.appendingPathComponent("2026-12-20-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        SessionManager.setName(session, "Kept")
        for (summary, model) in [("S1", "m1"), ("S2", "m2")] {
            try SessionManager.commitResult(
                .summarization,
                in: session,
                files: ["summary.md": summary, "description.txt": "D-\(summary)"],
                meta: ["summarization_meta": ["model": model]],
            )
        }
        return session
    }

    /// Every file and folder under `session` (relative path → content).
    static func snapshot(_ session: URL) throws -> [String: Data] {
        let root = session.standardizedFileURL.path
        var files: [String: Data] = [:]
        let walker = FileManager.default.enumerator(at: session, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walker?.nextObject() as? URL {
            let path = String(url.standardizedFileURL.path.dropFirst(root.count + 1))
            // Folders count too, so a leftover scratch folder shows up.
            let isFile = try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            files[path] = isFile ? try Data(contentsOf: url) : Data()
        }
        return files
    }

    @Test("A failed commit leaves the session as it was", arguments: Fault.allCases)
    func commitRollsBack(fault: Fault) throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let before = try Self.snapshot(session)

        #expect(throws: (any Error).self) {
            try SessionManager.commitResult(
                .summarization,
                in: session,
                files: ["summary.md": "S3"],
                meta: ["summarization_meta": ["model": "m3"]],
                fileOps: fault.ops(session: session),
            )
        }

        #expect(try Self.snapshot(session) == before)
    }

    @Test("A failed restore leaves the session as it was", arguments: Fault.allCases)
    func restoreRollsBack(fault: Fault) throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let before = try Self.snapshot(session)

        #expect(throws: (any Error).self) {
            try SessionManager.restorePrevious(.summarization, in: session, fileOps: fault.ops(session: session))
        }

        #expect(try Self.snapshot(session) == before)
    }

    @Test("A first commit that fails leaves no result and no scratch files")
    func firstCommitRollsBack() throws {
        let sessionsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-txn-\(UUID().uuidString)", isDirectory: true)
        let session = sessionsDir.appendingPathComponent("2026-12-20-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sessionsDir) }
        SessionManager.setName(session, "Kept")
        let before = try Self.snapshot(session)

        #expect(throws: (any Error).self) {
            try SessionManager.commitResult(
                .summarization,
                in: session,
                files: ["summary.md": "S1"],
                meta: [:],
                fileOps: Fault.metaWrite.ops(session: session),
            )
        }

        #expect(try Self.snapshot(session) == before)
    }
}
