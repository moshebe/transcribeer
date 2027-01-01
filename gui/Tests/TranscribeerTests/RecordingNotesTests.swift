import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct RecordingNotesTests {
    private let session = URL(fileURLWithPath: "/tmp/recording-notes-a")
    private let other = URL(fileURLWithPath: "/tmp/recording-notes-b")

    /// A store that writes into a dictionary. `saveDelay` is long, so only
    /// `flush` and `end` save unless a test waits.
    private func makeNotes(
        saveDelay: Duration = .seconds(60),
        saved: [URL: String] = [:],
    ) -> (RecordingNotes, Box) {
        let box = Box(files: saved)
        let notes = RecordingNotes(saveDelay: saveDelay)
        notes.write = { url, text in
            box.files[url] = text
            box.writes += 1
        }
        notes.read = { box.files[$0] ?? "" }
        return (notes, box)
    }

    @MainActor
    final class Box {
        var files: [URL: String]
        var writes = 0
        init(files: [URL: String]) { self.files = files }
    }

    /// Waits up to 60 s: the main actor is busy while the whole suite runs.
    private func waitUntil(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<6_000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("Typing saves after a short pause")
    func savesAfterPause() async throws {
        let (notes, box) = makeNotes(saveDelay: .milliseconds(20))
        notes.begin(session: session)
        notes.update("Ask about the budget")
        #expect(box.files[session] == nil)

        try await waitUntil { box.writes > 0 }
        #expect(box.files[session] == "Ask about the budget")
    }

    @Test("Fast typing writes once, with the last text")
    func debounces() async throws {
        let (notes, box) = makeNotes(saveDelay: .milliseconds(50))
        notes.begin(session: session)
        for text in ["A", "Ag", "Age", "Agenda"] { notes.update(text) }

        try await waitUntil { box.writes > 0 }
        #expect(box.files[session] == "Agenda")
        #expect(box.writes == 1)
    }

    @Test("Flush saves at once, and only a change")
    func flush() {
        let (notes, box) = makeNotes()
        notes.begin(session: session)
        notes.flush()
        #expect(box.writes == 0)

        notes.update("Next steps")
        notes.flush()
        notes.flush()
        #expect(box.files[session] == "Next steps")
        #expect(box.writes == 1)
    }

    @Test("End saves the text and detaches, so later typing goes nowhere")
    func endSavesAndDetaches() {
        let (notes, box) = makeNotes()
        notes.begin(session: session)
        notes.update("Decision: ship on Monday")
        notes.end()

        #expect(box.files[session] == "Decision: ship on Monday")
        #expect(notes.session == nil)
        #expect(notes.text == "Decision: ship on Monday")

        notes.update("lost")
        notes.flush()
        #expect(box.writes == 1)
    }

    @Test("A new recording saves the old notes first and loads its own")
    func beginSwitchesSession() {
        let (notes, box) = makeNotes(saved: [other: "Earlier text"])
        notes.begin(session: session)
        notes.update("First meeting")
        notes.begin(session: other)

        #expect(box.files[session] == "First meeting")
        #expect(notes.text == "Earlier text")
    }

    @Test("Hebrew and mixed text are saved as typed")
    func hebrewText() {
        let (notes, box) = makeNotes()
        notes.begin(session: session)
        let text = "לשאול על התקציב\nNext: send the deck"
        notes.update(text)
        notes.flush()
        #expect(box.files[session] == text)
    }

    @Test("Notes reach meta.json and keep the other fields")
    func writesMeta() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("recording-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        SessionManager.setName(dir, "Weekly sync")

        let notes = RecordingNotes()
        notes.begin(session: dir)
        notes.update("Check the numbers")
        notes.end()

        let meta = SessionManager.readMeta(dir)
        #expect(meta["notes"] as? String == "Check the numbers")
        #expect(meta["name"] as? String == "Weekly sync")
    }
}
