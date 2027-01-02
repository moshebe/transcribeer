import Foundation
import os
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "people")

/// The app's `PeopleBook` for the sessions folder: who is who over all
/// meetings. The History refresh keeps it up to date; the page, the summary,
/// the outline and a share read names from it.
///
/// The user's choices are in `people.json` in the sessions folder, next to
/// the meetings they are about. `transcribeer-mcp` reads the same file.
final class PeopleDirectory: @unchecked Sendable {
    static let shared = PeopleDirectory()

    /// Posted on the main thread after a choice of the user or a calendar
    /// match of past meetings, so open windows show the new names.
    static let didChangeNotification = Notification.Name("PeopleDirectory.didChange")

    private let lock = NSLock()
    private var root: URL?
    private var meetings: [[PersonRef]] = []
    private var choices = PeopleChoices()
    private var current = PeopleBook()

    /// Read every meeting of `sessionsDir`. Call it off the main thread.
    func load(sessionsDir: String) {
        update(sessionsDir: sessionsDir, sessions: SessionListCache.shared.load(sessionsDir: sessionsDir).sessions)
    }

    /// Take in the meetings of `sessionsDir` and the stored choices. Builds
    /// the book again only when one of them changed.
    @discardableResult
    func update(sessionsDir: String, sessions: [Session]) -> PeopleBook {
        let root = Self.folder(sessionsDir)
        let meetings = sessions.map(\.people)
        let choices = PeopleChoices.load(root: root)
        return lock.withLock {
            if self.root != root || self.meetings != meetings || self.choices != choices {
                self.root = root
                self.meetings = meetings
                self.choices = choices
                current = PeopleBook(meetings: meetings, choices: choices)
            }
            return current
        }
    }

    var book: PeopleBook { lock.withLock { current } }

    /// The book, when `session` is in the sessions folder; else `nil`.
    func book(for session: URL) -> PeopleBook? {
        lock.withLock { root?.path == session.deletingLastPathComponent().path ? current : nil }
    }

    /// Change and save the user's choices. Returns `false`, with nothing
    /// changed, when the file can't be written.
    @discardableResult
    @MainActor
    func change(_ edit: (inout PeopleChoices) -> Void) -> Bool {
        let saved = lock.withLock { () -> Bool in
            guard let root else { return false }
            var next = choices
            edit(&next)
            guard next != choices else { return true }
            do {
                try PrivateFile.write(next.encoded(), to: root.appendingPathComponent(PeopleChoices.fileName))
            } catch {
                logger.error("people.json write failed: \(error.localizedDescription, privacy: .private)")
                return false
            }
            choices = next
            current = PeopleBook(meetings: meetings, choices: next)
            return true
        }
        if saved { Self.postChange() }
        return saved
    }

    @MainActor
    static func postChange() {
        SessionIndexWriter.shared.peopleChanged()
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    private static func folder(_ sessionsDir: String) -> URL {
        URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
    }
}
