import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Restore Previous of a summary and the outline. The outline belongs to
/// the transcript: one that matches `transcript.txt` stays on disk.
extension SummaryThenOutlineTests {
    @Test("Restore Previous swaps the summary and keeps a fresh outline with its outline_meta, both ways")
    func restoreKeepsFreshOutline() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let config = Self.config(session)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await Self.summarize("## One", at: 1_800_000_000, session: session, config: config, fake: fake)
        fake.usage = TokenUsage(inputTokens: 2000, outputTokens: 500)
        try await Self.summarize("## Two", at: 1_800_000_100, session: session, config: config, fake: fake)
        let second = try #require(SessionOutline.load(folder: session)?.outline)

        try SessionManager.restorePrevious(.summarization, in: session)
        var detail = SessionManager.sessionDetail(session)
        #expect(detail.summary == "## One")
        #expect(detail.outline?.outline == second, "the outline belongs to the transcript")
        #expect(detail.outlineUsage?.inputTokens == 2000)
        #expect(detail.summarizationUsage?.completedAt == Date(timeIntervalSince1970: 1_800_000_000))

        try SessionManager.restorePrevious(.summarization, in: session)
        detail = SessionManager.sessionDetail(session)
        #expect(detail.summary == "## Two")
        #expect(detail.outline?.outline == second)
        #expect(detail.outlineUsage?.inputTokens == 2000)
    }

    @Test("An older meeting without an outline: Summarize Again brings one, and Restore Previous keeps it")
    func restoreKeepsNewOutlineOfOlderMeeting() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "## Older summary"],
            meta: ["summarization_meta": Self.usage(at: 1_700_000_000).dict()],
        )
        let config = Self.config(session)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await Self.summarize("## New", at: 1_800_000_000, session: session, config: config, fake: fake)
        #expect(SessionOutline.load(folder: session)?.status == .fresh)

        try SessionManager.restorePrevious(.summarization, in: session)
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.summary == "## Older summary")
        #expect(detail.outline?.status == .fresh)
        #expect(detail.outlineUsage != nil)
        #expect(!FileManager.default.fileExists(
            atPath: SessionManager.previousDir(session).appendingPathComponent(SessionOutline.fileName).path,
        ))
    }

    @Test("After a re-transcribe, Restore Previous keeps the fresh outline, not the stale one of the old summary")
    func restoreKeepsFreshOutlineAfterRetranscribe() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let config = Self.config(session)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await Self.summarize("## One", at: 1_800_000_000, session: session, config: config, fake: fake)
        let stale = try #require(SessionOutline.load(folder: session)?.outline)
        try SessionManager.commitResult(
            .transcription, in: session, files: ["transcript.txt": Self.labelled + "\n"], meta: [:],
        )
        try await Self.summarize("## Two", at: 1_800_000_100, session: session, config: config, fake: fake)
        let fresh = try #require(SessionOutline.load(folder: session))
        #expect(fresh.status == .fresh)
        #expect(fresh.outline.transcriptSHA256 != stale.transcriptSHA256)

        try SessionManager.restorePrevious(.summarization, in: session)
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.summary == "## One")
        #expect(detail.outline?.outline == fresh.outline)
        #expect(detail.outline?.status == .fresh)
        let previous = SessionManager.previousDir(session)
        #expect(SessionOutline.load(folder: previous)?.outline == stale, "the stale one stays in previous/")
    }

    @Test("A stale outline on disk still swaps with a restore")
    func restoreSwapsStaleOutline() async throws {
        let session = try Self.makeSession()
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let config = Self.config(session)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await Self.summarize("## One", at: 1_800_000_000, session: session, config: config, fake: fake)
        let first = try #require(SessionOutline.load(folder: session)?.outline)
        try await Self.summarize("## Two", at: 1_800_000_100, session: session, config: config, fake: Fake(reply: nil))
        #expect(SessionOutline.load(folder: session)?.outline == first, "a failed outline keeps the fresh one")
        // A new transcript makes the outline on disk stale.
        try SessionManager.commitResult(
            .transcription, in: session, files: ["transcript.txt": Self.labelled + "\n"], meta: [:],
        )

        try SessionManager.restorePrevious(.summarization, in: session)
        #expect(SessionManager.sessionDetail(session).summary == "## One")
        #expect(SessionOutline.load(folder: session)?.status == .stale, "the restored summary's own outline")
        #expect(SessionOutline.load(folder: SessionManager.previousDir(session)) != nil, "the stale one swapped")
    }
}
