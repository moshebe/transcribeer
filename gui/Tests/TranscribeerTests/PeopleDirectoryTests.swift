import Foundation
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

/// The app's people book, its file, and a rename on the meeting page.
/// Every name is invented.
@MainActor
struct PeopleDirectoryTests {
    private static let event = CalendarEvent(
        title: "Plan",
        start: Date(timeIntervalSince1970: 1_780_000_000),
        end: Date(timeIntervalSince1970: 1_780_003_600),
        isAllDay: false,
        calendarTitle: "Work",
        externalID: nil,
        organizerEmail: "dana.levi@example.com",
        selfStatus: .accepted,
        attendees: [
            .init(name: "dana.levi@example.com", email: "dana.levi@example.com", status: .accepted),
            .init(name: "Guest", email: nil, status: .accepted),
        ],
    )

    private static func makeRoot(_ ids: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-people-\(UUID().uuidString)")
        for id in ids {
            let dir = root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            SessionManager.setCalendarEvent(dir, event, stage: .stop)
        }
        return root
    }

    private static func directory(_ root: URL) -> PeopleDirectory {
        let directory = PeopleDirectory()
        directory.update(
            sessionsDir: root.path,
            sessions: SessionListCache().load(sessionsDir: root.path).sessions,
        )
        return directory
    }

    @Test("A rename on one page gives the name in every meeting, and it is saved")
    func renameEverywhere() throws {
        let root = try Self.makeRoot(["one", "two"])
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = Self.directory(root)
        func model(_ id: String) -> SessionCalendarModel {
            SessionCalendarModel(folder: root.appendingPathComponent(id), hooks: .init(directory: directory))
        }
        let one = model("one")
        #expect(one.people.map(\.name) == ["Dana Levi", "Guest"])
        #expect(one.name(email: Self.event.organizerEmail, name: nil) == "Dana Levi")

        try one.renamePerson(#require(one.people.first), to: "Dana L.")
        #expect(one.people.map(\.name) == ["Dana L.", "Guest"])
        #expect(model("two").people.map(\.name) == ["Dana L.", "Guest"])
        #expect(SessionPeople.edits(in: SessionManager.readMeta(one.folder)).isEmpty)
        #expect(Self.directory(root).book.person(key: "dana.levi@example.com")?.name == "Dana L.")
        let mode = try FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent(PeopleChoices.fileName).path,
        )[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("A guest without an email is renamed in this meeting only")
    func renameWithoutEmail() throws {
        let root = try Self.makeRoot(["one", "two"])
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = Self.directory(root)
        let hooks = SessionCalendarHooks(directory: directory)
        let one = SessionCalendarModel(folder: root.appendingPathComponent("one"), hooks: hooks)
        try one.renamePerson(#require(one.people.last), to: "Gil Tal")
        #expect(one.people.map(\.name) == ["Dana Levi", "Gil Tal"])
        let two = SessionCalendarModel(folder: root.appendingPathComponent("two"), hooks: hooks)
        #expect(two.people.map(\.name) == ["Dana Levi", "Guest"])
    }

    @Test("A session outside the sessions folder has no book; a failed save changes nothing")
    func outsideAndFailedSave() throws {
        let root = try Self.makeRoot(["one"])
        let directory = Self.directory(root)
        #expect(directory.book(for: root.appendingPathComponent("one")) != nil)
        #expect(directory.book(for: FileManager.default.temporaryDirectory.appendingPathComponent("x")) == nil)
        try FileManager.default.removeItem(at: root)
        #expect(!directory.change { $0.rename("dana.levi@example.com", to: "X") })
        #expect(directory.book.person(key: "dana.levi@example.com")?.name == "Dana Levi")
    }

    @Test("Text of the people views")
    func text() throws {
        let root = try Self.makeRoot(["one"])
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Self.directory(root).book
        let dana = try #require(book.person(key: "dana.levi@example.com"))
        #expect(PeopleText.detail(dana, book: book) == "dana.levi@example.com · 1 meeting")
        #expect(HistoryFilterPanel.editTitle(duplicates: 0) == "Edit People…")
        #expect(HistoryFilterPanel.editTitle(duplicates: 2).contains("2 possible duplicates"))
    }
}
