import Foundation
import Testing
@testable import TranscribeerApp

/// `SessionManager.commitResult` / `restorePrevious` and the persisted
/// failure record, on plain session folders.
@MainActor
struct SessionResultHistoryTests {
    static func makeSession() throws -> URL {
        let sessionsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-results-\(UUID().uuidString)", isDirectory: true)
        let session = sessionsDir.appendingPathComponent("2026-12-20-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        return session
    }

    static func read(_ session: URL, _ name: String) -> String? {
        try? String(contentsOf: session.appendingPathComponent(name), encoding: .utf8)
    }

    @Test("The first commit writes the result and keeps no previous version")
    func firstCommitHasNoPrevious() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "S1", "description.txt": "D1"],
            meta: ["summarization_meta": ["model": "m1"]],
        )

        #expect(Self.read(session, "summary.md") == "S1")
        #expect(Self.read(session, "description.txt") == "D1")
        #expect(!SessionManager.hasPrevious(.summarization, in: session))
        #expect(SessionManager.sessionDetail(session).restorableStages.isEmpty)
    }

    @Test("A second commit keeps one previous version; a third replaces it")
    func commitKeepsOneLevel() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        for index in 1...3 {
            try SessionManager.commitResult(
                .transcription,
                in: session,
                files: ["transcript.txt": "T\(index)"],
                meta: ["language": "l\(index)"],
            )
        }

        #expect(Self.read(session, "transcript.txt") == "T3")
        #expect(Self.read(session, "previous/transcript.txt") == "T2")
        #expect(SessionManager.readMeta(session)["language"] as? String == "l3")
    }

    @Test("Restore swaps files and meta fields, so a second restore undoes it")
    func restoreSwaps() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        SessionManager.setName(session, "Kept")
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "S1", "description.txt": "D1"],
            meta: ["summarization_meta": ["model": "m1"]],
        )
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "S2"],
            meta: ["summarization_meta": ["model": "m2"]],
        )
        #expect(Self.read(session, "description.txt") == nil, "no description from the older run")

        try SessionManager.restorePrevious(.summarization, in: session)
        #expect(Self.read(session, "summary.md") == "S1")
        #expect(Self.read(session, "description.txt") == "D1")
        #expect((SessionManager.readMeta(session)["summarization_meta"] as? [String: Any])?["model"] as? String == "m1")
        #expect(Self.read(session, "previous/summary.md") == "S2")
        #expect(SessionManager.readMeta(session)["name"] as? String == "Kept", "other meta fields stay")

        try SessionManager.restorePrevious(.summarization, in: session)
        #expect(Self.read(session, "summary.md") == "S2")
        #expect(Self.read(session, "description.txt") == nil)
        #expect((SessionManager.readMeta(session)["summarization_meta"] as? [String: Any])?["model"] as? String == "m2")
    }

    @Test("Restore without a previous version throws and changes nothing")
    func restoreWithoutPrevious() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try "T1".write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)

        #expect(throws: SessionResultError.self) {
            try SessionManager.restorePrevious(.transcription, in: session)
        }
        #expect(Self.read(session, "transcript.txt") == "T1")
    }

    @Test("A failure survives a re-read; a success of the same stage clears it, of another stage keeps it")
    func failurePersistence() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let failure = SessionFailure(
            stage: .summarization,
            message: "HTTP 500",
            failedAt: Date(timeIntervalSince1970: 1_800_000_000),
        )

        SessionManager.recordFailure(session, failure)
        #expect(SessionManager.sessionRow(session).lastFailure == failure)
        #expect(SessionManager.sessionDetail(session).lastFailure == failure)

        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T"], meta: [:])
        #expect(SessionManager.lastFailure(session) == failure)

        try SessionManager.commitResult(.summarization, in: session, files: ["summary.md": "S"], meta: [:])
        #expect(SessionManager.lastFailure(session) == nil)
    }

    @Test("Dismissing a failure removes it from meta.json")
    func dismissFailure() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        SessionManager.recordFailure(session, SessionFailure(stage: .transcription, message: "boom"))

        SessionManager.clearFailure(session)

        #expect(SessionManager.readMeta(session)[SessionManager.failureKey] == nil)
        #expect(SessionManager.sessionRow(session).lastFailure == nil)
    }

    @Test("A session without a failure record, or with a malformed one, has no failure", arguments: [
        #"{"name": "x"}"#,
        #"{"last_failure": "oops"}"#,
        #"{"last_failure": {"stage": "export", "message": "m"}}"#,
    ])
    func oldOrMalformedMeta(json: String) throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try json.write(to: session.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)

        #expect(SessionManager.sessionRow(session).lastFailure == nil)
    }

    @Test("History lists the session once; the previous folder is not a session")
    func previousFolderIsNotListed() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T1"], meta: [:])
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T2"], meta: [:])

        let sessions = SessionManager.listSessions(sessionsDir: session.deletingLastPathComponent().path)
        #expect(sessions.map(\.path.lastPathComponent) == [session.lastPathComponent])
    }

    @Test("Retention that removes the transcript also removes its previous version")
    func retentionRemovesPreviousTranscript() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try "S".write(to: session.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T1"], meta: [:])
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T2"], meta: [:])
        var settings = AppConfig.RetentionSettings()
        settings.deleteTranscript = true

        let files = RetentionService.filesToRemove(in: session, settings: settings).map(\.lastPathComponent)

        #expect(files == ["transcript.txt", "transcript.txt", "transcription.json"])
    }

    @Test("Retention removes a previous transcript left by an earlier sweep")
    func retentionRetriesPreviousTranscript() throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try "S".write(to: session.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T1"], meta: [:])
        try SessionManager.commitResult(.transcription, in: session, files: ["transcript.txt": "T2"], meta: [:])
        // An earlier sweep removed the current transcript only.
        try FileManager.default.removeItem(at: session.appendingPathComponent("transcript.txt"))
        var settings = AppConfig.RetentionSettings()
        settings.deleteTranscript = true

        let files = RetentionService.filesToRemove(in: session, settings: settings)

        #expect(files.map(\.lastPathComponent) == ["transcript.txt", "transcription.json"])
        #expect(files.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == SessionManager.previousFolder })
    }

    @Test("A run cancelled after its result arrived commits nothing", arguments: PipelineStage.allCases)
    func lateCancelCommitsNothing(stage: PipelineStage) async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let runner = PipelineRunner()
        let usage = PipelineUsage(
            backend: "openai",
            model: "m",
            inputTokens: nil,
            outputTokens: nil,
            audioSeconds: nil,
            costUSD: nil,
            durationSeconds: 1,
            completedAt: Date(),
        )

        // Main-actor tasks start only when the test suspends, so the cancel
        // lands before the commit runs.
        let commit = Task { @MainActor in
            switch stage {
            case .transcription:
                try runner.commitTranscript("new", session: session, config: AppConfig(), startedAt: Date())
            case .summarization:
                try runner.commitSummary("new", description: "d", usage: usage, session: session)
            }
        }
        commit.cancel()

        await #expect(throws: CancellationError.self) { try await commit.value }
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent(stage.resultFile).path))
        #expect(SessionManager.readMeta(session).isEmpty)
    }
}
