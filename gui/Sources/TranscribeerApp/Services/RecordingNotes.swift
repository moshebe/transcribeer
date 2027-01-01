import Foundation

/// The notes the user writes on the recording page, for the session that
/// records now.
///
/// Notes must never be lost, so each change is saved to `meta.json` after a
/// short pause in typing (`saveDelay`). A crash loses at most that pause. The
/// pipeline calls `flush()` when the capture stops and when the app quits,
/// before the summary reads the notes.
@Observable
@MainActor
final class RecordingNotes {
    /// The session the notes belong to. Nil while no recording runs.
    private(set) var session: URL?
    private(set) var text = ""

    /// Writes the notes of one session. Tests replace it.
    @ObservationIgnored var write: @MainActor (URL, String) -> Void = { SessionManager.setNotes($0, $1) }
    /// Reads the notes already saved for a session. Tests replace it.
    @ObservationIgnored var read: @MainActor (URL) -> String = { session in
        SessionManager.readMeta(session)["notes"] as? String ?? ""
    }

    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let saveDelay: Duration

    init(saveDelay: Duration = .milliseconds(400)) {
        self.saveDelay = saveDelay
    }

    /// Attach the notes to a new recording. Saves what the last one had.
    func begin(session: URL) {
        end()
        self.session = session
        text = read(session)
        savedText = text
    }

    /// Change the text and save it after a short pause. Ignored while no
    /// recording owns the notes.
    func update(_ newText: String) {
        guard session != nil, newText != text else { return }
        text = newText
        saveTask?.cancel()
        let delay = saveDelay
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Save now when the text changed since the last save.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard let session, text != savedText else { return }
        write(session, text)
        savedText = text
    }

    /// Save, then detach from the session. The text stays, so the page
    /// still shows it while it fades into the session page.
    func end() {
        flush()
        session = nil
    }
}
