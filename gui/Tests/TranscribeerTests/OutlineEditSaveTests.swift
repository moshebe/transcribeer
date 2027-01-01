import AppKit
import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// An outline the user edited is theirs: each save goes to its own folder,
/// a new summary, a restore or an automatic outline never replaces it, and
/// only "Make a New Outline…" does, with a previous version to restore.
/// The fake AI runs on the main actor while a job waits, so it can change
/// the session at that point, as the user would. No request leaves the test.
@MainActor
struct OutlineEditSaveTests {
    typealias Fake = SessionOutlineWriterTests.FakeAI

    static let created = Date(timeIntervalSince1970: 1_700_000_000)

    /// A session with a transcript, a summary and the AI's outline of the transcript.
    static func makeSession(staleOutline: Bool = false) throws -> URL {
        let session = try SummaryThenOutlineTests.makeSession()
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "## First summary"],
            meta: ["summarization_meta": SummaryThenOutlineTests.usage(at: 1_700_000_000).dict()],
        )
        let transcript = try Data(contentsOf: session.appendingPathComponent("transcript.txt"))
        let outline = SessionOutline(
            createdAt: created,
            backend: "ollama",
            model: "m",
            transcriptSHA256: staleOutline ? "old" : SessionOutline.sha256(transcript),
            topics: [.init(title: "Go-live", startSeconds: 0)],
            actionItems: [.init(text: "Find a volunteer", owner: "Maya Stone", startSeconds: 90)],
        )
        try outline.jsonData().write(to: session.appendingPathComponent(SessionOutline.fileName))
        return session
    }

    static func outline(_ session: URL) -> SessionOutline? {
        SessionOutline.load(folder: session)?.outline
    }

    /// Check off the first action item, as the check box does.
    static func checkOff(_ session: URL) throws {
        try SessionManager.editOutline(in: session, basedOn: created) { outline in
            outline.setDone(true, actionItem: 0)
        }
    }

    static func cleanUp(_ session: URL) {
        try? FileManager.default.removeItem(at: session.deletingLastPathComponent())
    }

    // MARK: - Save

    @Test("A change writes the file at once with edited_at, and keeps the transcript hash")
    func saveWrites() throws {
        let session = try Self.makeSession()
        defer { Self.cleanUp(session) }
        let change = try SessionManager.editOutline(in: session, basedOn: Self.created) { outline in
            outline.setDone(true, actionItem: 0, at: Date(timeIntervalSince1970: 1_800_000_000))
        }
        #expect(change?.before.isEdited == false)
        let loaded = try #require(SessionOutline.load(folder: session))
        #expect(loaded.status == .fresh)
        #expect(loaded.outline.actionItems[0].done)
        #expect(loaded.outline.editedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try SessionManager.editOutline(in: session, basedOn: Self.created) { _ in false } == nil)
    }

    @Test("A change based on another outline than the one on disk is not written")
    func replacedIsRefused() throws {
        let session = try Self.makeSession()
        defer { Self.cleanUp(session) }
        let before = try Data(contentsOf: session.appendingPathComponent(SessionOutline.fileName))
        #expect(throws: OutlineEditError.outlineReplaced) {
            try SessionManager.editOutline(in: session, basedOn: Date(timeIntervalSince1970: 1)) { outline in
                outline.setDone(true, actionItem: 0)
            }
        }
        #expect(try Data(contentsOf: session.appendingPathComponent(SessionOutline.fileName)) == before)
        try FileManager.default.removeItem(at: session.appendingPathComponent(SessionOutline.fileName))
        #expect(throws: OutlineEditError.outlineMissing) {
            try SessionManager.editOutline(in: session, basedOn: Self.created) { _ in true }
        }
    }

    // MARK: - A new summary, a summary edit, a restore

    @Test("A new summary keeps an edited outline, also when the transcript changed")
    func newSummaryKeepsEdit() async throws {
        let session = try Self.makeSession(staleOutline: true)
        defer { Self.cleanUp(session) }
        try Self.checkOff(session)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        try await SummaryThenOutlineTests.summarize(
            "## Second summary",
            at: 1_800_000_000,
            session: session,
            config: SummaryThenOutlineTests.config(session),
            fake: fake,
        )
        #expect(SummaryThenOutlineTests.read(session, "summary.md") == "## Second summary")
        let outline = try #require(Self.outline(session))
        #expect(outline.actionItems.map(\.done) == [true], "the edit stays")
        #expect(outline.topics.map(\.title) == ["Go-live"], "the AI outline did not replace it")
        #expect(fake.calls.isEmpty, "no paid call for an outline that would not be saved")
    }

    @Test("The user's first edit while the outline is made wins: the new AI outline is not saved")
    func editDuringOutlineCall() async throws {
        let session = try Self.makeSession()
        defer { Self.cleanUp(session) }
        let runner = PipelineRunner()
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let config = SummaryThenOutlineTests.config(session)
        let usage = SummaryThenOutlineTests.usage(at: 1_800_000_000)
        try runner.commitSummary("## Second summary", usage: usage, session: session)
        await runner.finishSummaryExtras(
            summary: "## Second summary",
            summaryCompletedAt: usage.completedAt,
            session: session,
            config: config,
            job: SummaryThenOutlineTests.job(session, config: config),
            complete: { system, user in
                try Self.checkOff(session)
                return try await fake.complete(system, user)
            },
        )
        let outline = try #require(Self.outline(session))
        #expect(outline.actionItems.map(\.done) == [true])
        #expect(outline.topics.map(\.title) == ["Go-live"])
        #expect(SummaryThenOutlineTests.read(session, "description.txt")?.hasPrefix("Maya and Alex") == true)
    }

    @Test("Restore Previous of the summary and a summary edit keep an edited outline in place")
    func restoreKeepsEdit() throws {
        let session = try Self.makeSession(staleOutline: true)
        defer { Self.cleanUp(session) }
        try Self.checkOff(session)
        try PipelineRunner().commitSummary(
            "## Second summary",
            usage: SummaryThenOutlineTests.usage(at: 1_800_000_000),
            session: session,
        )
        #expect(Self.outline(session)?.actionItems.map(\.done) == [true])
        try SessionManager.restorePrevious(.summarization, in: session)
        #expect(SummaryThenOutlineTests.read(session, "summary.md") == "## First summary")
        #expect(Self.outline(session)?.actionItems.map(\.done) == [true])
        try SessionManager.commitEditedSummary("## My summary", in: session)
        #expect(Self.outline(session)?.actionItems.map(\.done) == [true])
    }

    // MARK: - Outline jobs

    @Test("An outline job does not replace an edited outline and says why")
    func jobKeepsEdit() async throws {
        let session = try Self.makeSession(staleOutline: true)
        defer { Self.cleanUp(session) }
        try Self.checkOff(session)
        let config = SummaryThenOutlineTests.config(session)
        let job = ProcessingJob(item: QueuedSession(session: session, config: config, job: .outline), order: 1)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let result = await PipelineRunner().runOutlineJob(job, complete: fake.complete)
        #expect(!result.ok)
        #expect(result.error == PipelineRunner.outlineEditedError)
        #expect(Self.outline(session)?.actionItems.map(\.done) == [true])
        #expect(!SessionManager.hasReplacedOutline(session))
    }

    @Test("Make a New Outline after a confirm replaces the edit, and Restore Previous Outline swaps them")
    func confirmedReplaceAndRestore() async throws {
        let session = try Self.makeSession(staleOutline: true)
        defer { Self.cleanUp(session) }
        try Self.checkOff(session)
        let config = SummaryThenOutlineTests.config(session)
        var item = QueuedSession(session: session, config: config, job: .outline)
        item.replacesEditedOutline = true
        let job = ProcessingJob(item: item, order: 1)
        let fake = Fake(reply: SessionOutlineWriterTests.reply)
        let result = await PipelineRunner().runOutlineJob(job, complete: fake.complete)
        #expect(result.ok)
        let fresh = try #require(SessionOutline.load(folder: session))
        #expect(fresh.status == .fresh)
        #expect(!fresh.outline.isEdited)
        #expect(fresh.outline.topics.map(\.title) == ["Go-live date", "Support rota"])
        #expect(SessionManager.hasReplacedOutline(session))

        try SessionManager.restoreReplacedOutline(in: session)
        #expect(Self.outline(session)?.actionItems.map(\.done) == [true], "the edited outline is back")
        try SessionManager.restoreReplacedOutline(in: session)
        let again = Self.outline(session)?.topics.map(\.title)
        #expect(again == ["Go-live date", "Support rota"], "a second restore undoes")
    }

    @Test("Make Outlines in Settings skips an edited outline, also when the transcript changed")
    func backfillSkipsEdit() throws {
        let session = try Self.makeSession(staleOutline: true)
        defer { Self.cleanUp(session) }
        let sessionsDir = session.deletingLastPathComponent().path
        #expect(OutlineBackfill.candidates(sessionsDir: sessionsDir).map(\.folder.lastPathComponent) == [
            session.lastPathComponent,
        ])
        try Self.checkOff(session)
        #expect(OutlineBackfill.candidates(sessionsDir: sessionsDir).isEmpty)
    }

    // MARK: - Split

    @Test("A split keeps an edited outline that is stale: done items stay, and both halves stay stale")
    func splitKeepsEdit() async throws {
        let (root, session) = try SessionSplitterGuardTests().makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = "[00:00 -> 00:03] You: first part\n[00:05 -> 00:07] You: second part\n"
        try transcript.write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        var outline = SessionOutline(
            createdAt: Self.created,
            backend: "ollama",
            model: "m",
            transcriptSHA256: "older transcript",
            topics: [.init(title: "First", startSeconds: 0)],
            actionItems: [.init(text: "First task", startSeconds: 2), .init(text: "Second task", startSeconds: 5)],
        )
        outline.setDone(true, actionItem: 1)
        outline.add(.actionItem, .init(text: "Added task"))
        try outline.jsonData().write(to: session.appendingPathComponent(SessionOutline.fileName))

        let second = try await SessionSplitter.split(session: session, at: 4, sessionsDir: root.path, exportFormats: [])

        let left = try #require(SessionOutline.load(folder: session))
        #expect(left.isStale)
        #expect(left.outline.actionItems.map(\.text) == ["First task", "Added task"])
        let right = try #require(SessionOutline.load(folder: second))
        #expect(right.isStale)
        #expect(right.outline.topics.isEmpty)
        #expect(right.outline.actionItems == [.init(text: "Second task", startSeconds: 1, done: true)])
    }

    // MARK: - Speaker rename

    @Test("A speaker rename renames the owner in the outline and its undo renames it back")
    func speakerRenameRenamesOwner() throws {
        let session = try Self.makeSession()
        defer { Self.cleanUp(session) }
        try Self.checkOff(session)
        let runner = PipelineRunner()
        let config = SummaryThenOutlineTests.config(session)
        runner.setSpeakerNames(SpeakerNames(["Speaker 1": "Maya Levi"]), session: session, config: config)
        let outline = try #require(Self.outline(session))
        #expect(outline.actionItems[0].owner == "Maya Levi")
        #expect(outline.actionItems[0].done, "the done state stays")
        runner.setSpeakerNames(SpeakerNames(["Speaker 1": "Maya Stone"]), session: session, config: config)
        #expect(Self.outline(session)?.actionItems[0].owner == "Maya Stone")
    }

    // MARK: - Edit state

    @Test("An open field is saved to its own folder when another session opens")
    func fieldSavesToItsFolder() throws {
        let first = try Self.makeSession()
        let second = try Self.makeSession()
        defer {
            Self.cleanUp(first)
            Self.cleanUp(second)
        }
        let state = OutlineEditState(center: NotificationCenter())
        let store = OutlineEditStore(undoManager: nil) { _ in }
        let apply: OutlineEditState.Apply = { op, folder, base in store.apply(op, in: folder, basedOn: base) }
        let item = SessionOutline.ItemID(.actionItem, 0)
        state.begin(
            .item(item),
            current: Self.outline(first)?.text(of: item),
            session: first,
            base: Self.created,
            apply: apply,
        )
        state.text = "Find two volunteers"
        // The page now shows `second`; the switch saves the open field.
        state.commit()
        #expect(Self.outline(first)?.actionItems[0].text == "Find two volunteers")
        #expect(Self.outline(second)?.actionItems[0].text == "Find a volunteer")
        #expect(!state.isEditing)
    }

    @Test("A quit saves an open field; Esc and an empty new item save nothing")
    func quitSavesAndCancelDoesNot() throws {
        let session = try Self.makeSession()
        defer { Self.cleanUp(session) }
        let center = NotificationCenter()
        let state = OutlineEditState(center: center)
        let store = OutlineEditStore(undoManager: nil) { _ in }
        let apply: OutlineEditState.Apply = { op, folder, base in store.apply(op, in: folder, basedOn: base) }

        state.begin(.new(.decision), current: nil, session: session, base: Self.created, apply: apply)
        state.text = "   "
        state.commit()
        #expect(Self.outline(session)?.decisions.isEmpty == true)

        state.begin(.new(.decision), current: nil, session: session, base: Self.created, apply: apply)
        state.text = "Keep the rota"
        state.cancel()
        #expect(Self.outline(session)?.decisions.isEmpty == true)

        state.begin(.new(.decision), current: nil, session: session, base: Self.created, apply: apply)
        state.text = "Keep the rota"
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(Self.outline(session)?.decisions == [.init(text: "Keep the rota", startSeconds: nil)])
    }

    // MARK: - Text

    @Test("The count says how many action items are done; an emptied outline says so")
    func counts() {
        var outline = SessionOutline(createdAt: Self.created, backend: "b", model: "m", transcriptSHA256: "")
        #expect(SessionOutlineText.counts(outline) == "No items")
        outline.topics = [.init(title: "Go-live", startSeconds: 0)]
        outline.actionItems = [
            .init(text: "A", startSeconds: 1, done: true), .init(text: "B", startSeconds: 2),
            .init(text: "C", startSeconds: nil),
        ]
        #expect(SessionOutlineText.counts(outline) == "1 topic · 3 action items, 1 done")
        #expect(SessionOutlineText.accessibilityLabel(text: "A", detail: "Maya", seconds: 61) == "A, Maya, at 01:01")
        #expect(SessionOutlineText.accessibilityLabel(text: "C", detail: nil, seconds: nil) == "C")
    }

    // MARK: - Undo

    @Test("Undo puts back an edit, a delete and an add; Redo does them again")
    func undoRedo() throws {
        let session = try Self.makeSession()
        defer { Self.cleanUp(session) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        var changed: [URL] = []
        let store = OutlineEditStore(undoManager: undo) { changed.append($0) }

        func step(_ op: OutlineOp) {
            undo.beginUndoGrouping()
            #expect(store.apply(op, in: session, basedOn: Self.created) == nil)
            undo.endUndoGrouping()
        }
        step(.update(.init(.actionItem, 0), .init(text: "Find two volunteers", owner: "Maya Stone")))
        step(.delete(.init(.topic, 0)))
        step(.add(.actionItem, .init(text: "Book a room")))
        #expect(Self.outline(session)?.actionItems.map(\.text) == ["Find two volunteers", "Book a room"])
        #expect(undo.undoActionName == "Add Action Item")

        undo.undo()
        #expect(Self.outline(session)?.actionItems.map(\.text) == ["Find two volunteers"])
        undo.undo()
        #expect(Self.outline(session)?.topics.map(\.title) == ["Go-live"])
        undo.undo()
        let original = try #require(Self.outline(session))
        #expect(original.actionItems.map(\.text) == ["Find a volunteer"])
        #expect(!original.isEdited, "undo of every change gives back the AI's outline")

        undo.redo()
        #expect(Self.outline(session)?.actionItems.map(\.text) == ["Find two volunteers"])
        #expect(changed.allSatisfy { $0 == session })
    }
}
