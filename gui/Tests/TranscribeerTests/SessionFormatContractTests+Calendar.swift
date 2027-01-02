import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// The pinned `v0.4-calendar-choice` session: an event the user picked, with
/// location, agenda, the summary switch and edits to the invited people.
extension SessionFormatContractTests {
    static let calendarChoice = "v0.4-calendar-choice"

    @Test("A v0.4 session with a picked event loads in the app and in the MCP reader alike")
    func calendarChoiceSessionLoads() throws {
        let session = try Self.copySession(Self.calendarChoice)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let event = try #require(SessionManager.readCalendarEvent(session))
        #expect(event.title == "Launch planning")
        #expect(event.location == "Room 3")
        #expect(event.organizerName == "Noa Ben-David")
        #expect(event.agenda == "Review the launch checklist.\nDecide the release date.")

        let meta = SessionManager.readMeta(session)
        #expect(SessionManager.calendarMatchStage(meta) == .user)
        #expect(SessionManager.isCalendarChosenByUser(meta))
        #expect(SessionManager.calendarInSummary(meta))
        let people = SessionPeople.people(in: meta)
        #expect(people.map(\.name) == ["Noa B.", "", "Omer Tal"])

        let record = try SessionStore(root: session.deletingLastPathComponent()).session(id: Self.calendarChoice)
        #expect(record.title == SessionManager.sessionRow(session).name)
        #expect(record.calendarAgenda == event.agenda)
        #expect(record.calendarLocation == event.location)
        #expect(record.calendarStart == event.start)
        #expect(record.invited.map(\.key) == people.map(\.key))
        #expect(record.invited.map(\.nameWithoutEmail) == people.map(\.nameWithoutEmail))
    }

    @Test("A v0.3 session reads with no people edits and the summary switch off")
    func olderSessionHasNoChoice() throws {
        let session = try Self.copySession(Self.current)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let meta = SessionManager.readMeta(session)
        #expect(!SessionManager.isCalendarChosenByUser(meta))
        #expect(!SessionManager.calendarInSummary(meta))
        #expect(SessionPeople.edits(in: meta).isEmpty)
        #expect(SessionManager.readCalendarEvent(session)?.agenda == nil)
    }

    @Test("The calendar choice writers produce the pinned v0.4 meta.json")
    func calendarChoiceWritersMatchPinnedMeta() throws {
        let session = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: session) }
        let date = { (iso: String) in Self.date(iso) ?? .distantPast }

        SessionManager.setRecordingTimes(
            session,
            startedAt: date("2026-11-09T14:02:10.000Z"),
            endedAt: date("2026-11-09T14:41:30.000Z"),
        )
        let event = CalendarEvent(
            title: "Launch planning",
            start: date("2026-11-09T14:00:00.000Z"),
            end: date("2026-11-09T14:45:00.000Z"),
            isAllDay: false,
            calendarTitle: "Work",
            externalID: "evt-456",
            organizerEmail: "noa@example.com",
            selfStatus: .accepted,
            attendees: [
                .init(name: "Noa Ben-David", email: "noa@example.com", status: .accepted),
                .init(name: "Lior Katz", email: "lior@example.com", status: .declined),
                .init(name: nil, email: "guest@example.org", status: .pending),
            ],
            organizerName: "Noa Ben-David",
            location: "Room 3",
            agenda: "Review the launch checklist.\nDecide the release date.",
        )
        SessionManager.chooseCalendarEvent(session, event)
        SessionManager.setPeopleEdits(session, .init(
            added: ["Omer Tal"],
            removed: ["lior@example.com"],
            renamed: ["noa@example.com": "Noa B."],
        ))

        let written = try Self.json(session.appendingPathComponent("meta.json"))
        let pinned = try Self.json(E2EPaths.sessions.appendingPathComponent("\(Self.calendarChoice)/meta.json"))
        #expect(written == pinned)
    }
}
