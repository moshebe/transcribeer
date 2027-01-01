import AppKit
import Foundation
import Testing
@testable import TranscribeerApp

/// Saving a summary that the user edited, the `summary_edited_at` record,
/// and the protection against "Summarize Again".
@MainActor
struct SummaryEditTests {
    struct InjectedFailure: Error {}

    static let noBase = SessionManager.SummaryBase(completedAt: nil)

    static func usage(at seconds: TimeInterval) -> PipelineUsage {
        PipelineUsage(
            backend: "ollama",
            model: "m2",
            inputTokens: 1,
            outputTokens: 1,
            audioSeconds: nil,
            costUSD: 0,
            durationSeconds: 1,
            completedAt: Date(timeIntervalSince1970: seconds),
        )
    }

    private static let original = "# Notes\n\nThe launch stays on the 19th.\n\n| A | B |\n|---|---|\n| 1 | 2 |\n"

    private func makeSession(summary: String = original) throws -> URL {
        let session = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-edit-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("2026-12-20-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        SessionManager.setName(session, "Weekly sync")
        try SessionManager.commitResult(
            .summarization, in: session, files: ["summary.md": summary], meta: ["summarization_meta": ["model": "m1"]],
        )
        return session
    }

    private func summaryBytes(_ session: URL) throws -> Data {
        try Data(contentsOf: session.appendingPathComponent("summary.md"))
    }

    @Test("A save writes the text as it is and records the edit in meta.json")
    func saveWritesFileAndMeta() throws {
        let session = try makeSession()
        let edited = Self.original.replacingOccurrences(of: "19th", with: "20th")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try SessionManager.saveEditedSummary(edited, in: session, at: date)
        #expect(try summaryBytes(session) == Data(edited.utf8))
        let meta = SessionManager.readMeta(session)
        #expect(SessionManager.summaryEditedAt(in: meta) == date)
        #expect(meta["name"] as? String == "Weekly sync")
        #expect(SessionManager.sessionDetail(session).summaryEditedAt == date)
    }

    @Test("Text the user did not touch stays byte for byte, CRLF and no last line break included")
    func untouchedBytes() throws {
        let original = "Line one\r\nשורה שתיים\r\n| a | b |"
        let session = try makeSession(summary: original)
        let edited = original.replacingOccurrences(of: "one", with: "1")
        try SessionManager.saveEditedSummary(edited, in: session)
        #expect(try summaryBytes(session) == Data("Line 1\r\nשורה שתיים\r\n| a | b |".utf8))
    }

    @Test("Opening and closing the editor without a change writes nothing")
    func noChangeNoWrite() throws {
        let session = try makeSession()
        let metaBefore = try Data(contentsOf: session.appendingPathComponent("meta.json"))
        try SessionManager.saveEditedSummary(Self.original, in: session)
        #expect(try Data(contentsOf: session.appendingPathComponent("meta.json")) == metaBefore)
        #expect(SessionManager.sessionDetail(session).summaryEditedAt == nil)
    }

    @Test("A failed save leaves the summary and meta.json as they were")
    func failedSaveRollsBack() throws {
        let session = try makeSession()
        let metaBefore = try Data(contentsOf: session.appendingPathComponent("meta.json"))
        let ops = SessionFileOps(
            move: SessionFileOps.live.move,
            write: { data, dest in
                if dest.lastPathComponent == "meta.json" { throw InjectedFailure() }
                try SessionFileOps.live.write(data, dest)
            },
        )
        #expect(throws: InjectedFailure.self) {
            try SessionManager.saveEditedSummary("changed", in: session, fileOps: ops)
        }
        #expect(try summaryBytes(session) == Data(Self.original.utf8))
        #expect(try Data(contentsOf: session.appendingPathComponent("meta.json")) == metaBefore)
    }

    @Test("A new summary moves the edit to the previous version; Restore brings it back with its record")
    func newSummaryKeepsEditAsPrevious() throws {
        let session = try makeSession()
        try SessionManager.saveEditedSummary("My edit", in: session)
        #expect(EditedSummaryPolicy.needsConfirmation(session))

        let runner = PipelineRunner()
        let usage = PipelineUsage(
            backend: "ollama",
            model: "m2",
            inputTokens: 1,
            outputTokens: 1,
            audioSeconds: 0,
            costUSD: 0,
            durationSeconds: 1,
            completedAt: Date(),
        )
        try runner.commitSummary("New AI text", usage: usage, session: session)
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "New AI text")
        #expect(SessionManager.sessionDetail(session).summaryEditedAt == nil)
        #expect(!EditedSummaryPolicy.needsConfirmation(session))

        try SessionManager.restorePrevious(.summarization, in: session)
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "My edit")
        #expect(SessionManager.sessionDetail(session).summaryEditedAt != nil)
    }

    @Test("The runner saves an edit when no summary of the session is being written")
    func runnerSavesWhenIdle() throws {
        let session = try makeSession()
        let runner = PipelineRunner()
        #expect(runner.saveEditedSummary("edit", session: session) == nil)
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "edit")
    }

    @Test("The confirmation says that the edit becomes the previous version")
    func confirmationText() {
        #expect(EditedSummaryPolicy.message(hasPrevious: false).contains("Restore Previous"))
        #expect(EditedSummaryPolicy.message(hasPrevious: true).contains("removed"))
        #expect(!EditedSummaryPolicy.needsConfirmation(URL(fileURLWithPath: "/nonexistent-session")))
    }

    // MARK: - Edit state

    @Test("The save goes to the session where the edit started, also after another session opens")
    func saveGoesToEditedSession() {
        let state = SummaryEditState()
        let first = URL(fileURLWithPath: "/tmp/first")
        var saved: [(URL, String)] = []
        state.start(session: first, text: "A", caret: nil, base: Self.noBase)
        state.text = "AB"
        let outcome = state.finish { url, text, _ in
            saved.append((url, text))
            return nil
        }
        #expect(outcome == .closed(changed: true))
        #expect(saved.map(\.0) == [first])
        #expect(saved.map(\.1) == ["AB"])
        #expect(!state.isEditing)
    }

    @Test("A failed last save keeps the editor open with the text")
    func failedFinishKeepsText() {
        let state = SummaryEditState()
        state.start(session: URL(fileURLWithPath: "/tmp/s"), text: "A", caret: 0, base: Self.noBase)
        state.text = "AB"
        #expect(state.finish { _, _, _ in .error("disk full") } == .saveFailed)
        #expect(state.isEditing)
        #expect(state.text == "AB")
        #expect(state.status == .failed("disk full"))
    }

    @Test("Finishing with no change saves nothing")
    func finishWithoutChange() {
        let state = SummaryEditState()
        state.start(session: URL(fileURLWithPath: "/tmp/s"), text: "A", caret: nil, base: Self.noBase)
        var calls = 0
        let outcome = state.finish { _, _, _ in
            calls += 1
            return nil
        }
        #expect(outcome == .closed(changed: false))
        #expect(calls == 0)
    }

    @Test("Quit within the save delay saves the last words")
    func saveOnQuit() {
        let center = NotificationCenter()
        let state = SummaryEditState(center: center)
        state.delay = .seconds(60)
        let folder = URL(fileURLWithPath: "/tmp/s")
        var saved: [(URL, String)] = []
        let save: SummaryEditState.Save = { url, text, _ in
            saved.append((url, text))
            return nil
        }
        state.start(session: folder, text: "Notes", caret: nil, base: Self.noBase)
        state.text = "Notes and the last words"
        state.textDidChange(save: save)
        #expect(saved.isEmpty)
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(saved.map(\.1) == ["Notes and the last words"])
        #expect(saved.map(\.0) == [folder])
        #expect(state.status == .saved)
    }

    @Test("Quit with nothing new saves nothing")
    func quitWithoutChange() {
        let center = NotificationCenter()
        let state = SummaryEditState(center: center)
        var calls = 0
        state.start(session: URL(fileURLWithPath: "/tmp/s"), text: "A", caret: nil, base: Self.noBase)
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        state.textDidChange { _, _, _ in
            calls += 1
            return nil
        }
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(calls == 0)
    }

    // MARK: - Another summary on disk

    private static func base(_ session: URL) -> SessionManager.SummaryBase {
        SessionManager.SummaryBase(meta: SessionManager.readMeta(session))
    }

    @Test("A save against another summary than the one the edit started from writes nothing")
    func saveRefusedForAnotherSummary() throws {
        let session = try makeSession()
        let started = Self.base(session)
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "New"],
            meta: ["summarization_meta": ["completed_at": "2027-01-01T10:00:00Z"]],
        )
        #expect(throws: SummaryEditError.summaryReplaced) {
            try SessionManager.saveEditedSummary("Old text, edited", in: session, basedOn: started)
        }
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "New")
        #expect(SessionManager.sessionDetail(session).summaryEditedAt == nil)
        // An edit keeps `completed_at`, so a second save of the same edit goes on.
        let now = Self.base(session)
        try SessionManager.saveEditedSummary("New, edited", in: session, basedOn: now)
        try SessionManager.saveEditedSummary("New, edited twice", in: session, basedOn: now)
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "New, edited twice")
    }

    @Test("Start an edit, commit a new summary, finish the edit: the new summary stays")
    func newSummaryWinsOverOpenEdit() throws {
        let session = try makeSession()
        let runner = PipelineRunner()
        let state = SummaryEditState(center: NotificationCenter())
        let detail = SessionManager.sessionDetail(session)
        state.start(session: session, text: detail.summary, caret: nil, base: detail.summaryBase)
        state.text = "Typed before the new summary"
        try runner.commitSummary("New AI text", usage: Self.usage(at: 1_800_000_000), session: session)

        #expect(state.finish(save: SummaryEditGate.save(with: runner)) == .saveFailed)
        #expect(state.summaryReplaced)
        #expect(state.isEditing && state.text == "Typed before the new summary")
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "New AI text")
        #expect(state.discard() == .closed(changed: false))
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "New AI text")
    }

    @Test("Restore Previous while the editor is open: the restored summary stays until the user decides")
    func restoreWhileEditing() throws {
        let session = try makeSession()
        try SessionManager.commitResult(
            .summarization,
            in: session,
            files: ["summary.md": "Second"],
            meta: ["summarization_meta": ["completed_at": "2027-01-01T10:00:00Z"]],
        )
        let runner = PipelineRunner()
        let state = SummaryEditState(center: NotificationCenter())
        state.start(session: session, text: "Second", caret: nil, base: Self.base(session))
        state.text = "Second, edited"
        #expect(runner.restorePrevious(.summarization, session: session, config: AppConfig()).ok)

        #expect(state.finish(save: SummaryEditGate.save(with: runner)) == .saveFailed)
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == Self.original)
        #expect(state.useText(putBack: SummaryEditGate.putBack(with: runner)))
        #expect(String(bytes: try summaryBytes(session), encoding: .utf8) == "Second, edited")
        let previous = SessionManager.previousDir(session).appendingPathComponent("summary.md")
        #expect(try String(contentsOf: previous, encoding: .utf8) == Self.original, "the restored one is kept")
        #expect(SessionManager.sessionDetail(session).summaryEditedAt != nil)
        #expect(state.finish(save: SummaryEditGate.save(with: runner)) == .closed(changed: true))
    }

    @Test("After the refusal no save is tried again until the user decides")
    func noRetryAfterRefusal() {
        let state = SummaryEditState(center: NotificationCenter())
        state.start(session: URL(fileURLWithPath: "/tmp/s"), text: "A", caret: nil, base: Self.noBase)
        state.text = "AB"
        var calls = 0
        let save: SummaryEditState.Save = { _, _, _ in
            calls += 1
            return .replaced
        }
        #expect(!state.flush(save: save))
        state.text = "ABC"
        #expect(!state.flush(save: save))
        #expect(calls == 1)
        #expect(state.status == .failed(SummarySaveFailure.replaced.message))
    }

    @Test("A double click opens the editor at the start of the block")
    func sourceOffsets() {
        let text = "# Notes\n\nFirst paragraph.\n\n- Alex: send\n- דנה: לעדכן"
        let blocks = SummaryBlocks.split(text)
        let offsets = SummaryBlocks.sourceOffsets(of: blocks, in: text)
        let starts = offsets.map { (text as NSString).substring(from: $0).prefix(5) }
        #expect(starts == ["# Not", "First", "- Ale", "- דנה"])
    }
}
