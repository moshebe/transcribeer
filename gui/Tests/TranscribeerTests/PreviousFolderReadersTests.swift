import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// The kept previous version in `previous/` is for "Restore Previous" only.
/// History search and the MCP server's session store must see the current
/// result and nothing from `previous/`.
@MainActor
struct PreviousFolderReadersTests {
    /// A sessions folder with one session: current words "zebra", previous
    /// words "walrus", in both the transcript and the summary.
    static func makeSessions() throws -> (root: URL, session: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-previous-\(UUID().uuidString)", isDirectory: true)
        let session = root.appendingPathComponent("2026-12-20-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        SessionManager.setName(session, "Planning")
        for word in ["walrus", "zebra"] {
            try SessionManager.commitResult(
                .transcription,
                in: session,
                files: ["transcript.txt": "[00:01 -> 00:03] You: the \(word) plan"],
                meta: [:],
            )
            try SessionManager.commitResult(
                .summarization,
                in: session,
                files: ["summary.md": "## The \(word) plan"],
                meta: [:],
            )
        }
        #expect(SessionManager.hasPrevious(.transcription, in: session))
        #expect(SessionManager.hasPrevious(.summarization, in: session))
        return (root, session)
    }

    @Test("History search finds the current result, not the previous one")
    func historySearchIgnoresPrevious() async throws {
        let (root, session) = try Self.makeSessions()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = HistorySearchTarget(id: session.path, path: session)
        let service = HistorySearchService()

        #expect(try await service.search(query: "walrus", in: [target]).isEmpty)
        #expect(try await service.search(query: "zebra", in: [target])[target.id] != nil)
    }

    @Test("The MCP session store lists one session and reads the current result")
    func sessionStoreIgnoresPrevious() throws {
        let (root, _) = try Self.makeSessions()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)

        let records = store.list()
        #expect(records.map(\.id) == ["2026-12-20-1000"])
        let record = try #require(records.first)
        #expect(store.transcript(of: record)?.contains("zebra") == true)
        #expect(store.summary(of: record) == "## The zebra plan")
    }
}
