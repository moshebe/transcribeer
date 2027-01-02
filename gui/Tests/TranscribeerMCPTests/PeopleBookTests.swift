import Foundation
import Testing
import TranscribeerSessions

/// Who is who over all meetings. Every name is invented.
struct PeopleBookTests {
    private static func guest(_ email: String, _ name: String? = nil) -> PersonRef {
        PersonRef(name: name ?? email, email: email)
    }

    private static func seen(_ name: String) -> PersonRef { PersonRef(name: name) }

    private static func names(_ book: PeopleBook) -> Set<String> { Set(book.people.map(\.label)) }

    // MARK: - Names

    @Test("A calendar that repeats the email as the name gives no name")
    func emailIsNoName() {
        let noName = PersonRef(name: nil, email: "DANA@example.com ")
        #expect(PersonRef(name: "Dana@example.com", email: "dana@example.com") == noName)
        #expect(PersonRef(name: "dana@example.com") == PersonRef(name: nil, email: "dana@example.com"))
        #expect(PersonRef(name: "  ").key == nil)
    }

    @Test("The real name from one meeting is used for the same email in every meeting")
    func nameFromAnotherMeeting() throws {
        let book = PeopleBook(meetings: [
            [Self.guest("misha@example.com")],
            [Self.guest("misha@example.com", "Michael Tal")],
            [Self.guest("MISHA@example.com")],
        ])
        #expect(book.people.count == 1)
        let person = try #require(book.people.first)
        #expect(person.label == "Michael Tal")
        #expect(person.meetings == 3)
        #expect(!person.isGuess)
    }

    @Test("The name most meetings give wins; the user's name wins over all")
    func nameOrder() {
        let meetings = [
            [Self.guest("d@example.com", "Dana")], [Self.guest("d@example.com", "Dana Levi")],
            [Self.guest("d@example.com", "Dana Levi")],
        ]
        #expect(PeopleBook(meetings: meetings).people.map(\.name) == ["Dana Levi"])
        var choices = PeopleChoices()
        choices.rename("d@example.com", to: "Dana L.")
        #expect(PeopleBook(meetings: meetings, choices: choices).people.map(\.name) == ["Dana L."])
    }

    @Test("With no name anywhere, a readable name comes from the email", arguments: [
        ("dana.levi@example.com", "Dana Levi"), ("dana_ben-david@example.com", "Dana Ben David"),
        ("dana@example.com", "Dana"), ("dana.levi+cal@example.com", "Dana Levi"),
        ("dlevi42@example.com", nil), ("dev-team@example.com", nil), ("no-reply@example.com", nil),
        ("c_abc@group.calendar.google.com", nil), ("a@example.com", nil), ("broken", nil),
    ])
    func readableEmail(email: String, expected: String?) {
        #expect(EmailName.readable(email) == expected)
        let shown = PeopleBook(meetings: [[PersonRef(name: nil, email: email)]]).people.first?.label
        #expect(shown == expected ?? email)
    }

    // MARK: - Joins

    @Test("A full name with no email joins the one person with that name")
    func joinsFullName() throws {
        let book = PeopleBook(meetings: [[Self.guest("ron.katz@example.com")], [Self.seen("Ron  Katz")]])
        #expect(Self.names(book) == ["Ron Katz"])
        #expect(try #require(book.people.first).keys == ["ron.katz@example.com", "name:ron katz"])
        #expect(book.suggestions.isEmpty)
    }

    @Test("A person with two names in two meetings shows once in each")
    func joinsOtherName() {
        let book = PeopleBook(meetings: [
            [Self.guest("noa@example.com", "Noa Ben-David")],
            [Self.guest("noa@example.com", "Noa Peretz"), Self.seen("Noa Peretz")],
        ])
        #expect(book.people.count == 1)
    }

    @Test("Two people with one name stay apart, with labels that differ, and are suggested")
    func equalNames() {
        let book = PeopleBook(meetings: [
            [Self.guest("dana@one.example", "Dana Levi")], [Self.guest("dana@two.example", "Dana Levi")],
            [Self.seen("Dana Levi")],
        ])
        #expect(Self.names(book) == ["Dana Levi (one.example)", "Dana Levi (two.example)", "Dana Levi"])
        #expect(!book.suggestions.isEmpty)
        #expect(book.suggestions.allSatisfy { $0.source.name == "Dana Levi" })
        let oneDomain = PeopleBook(meetings: [
            [Self.guest("d1@one.example", "Dana Levi"), Self.guest("d2@one.example", "Dana Levi")],
        ])
        #expect(Self.names(oneDomain) == ["Dana Levi (d1@one.example)", "Dana Levi (d2@one.example)"])
    }

    @Test("A first name is suggested for the only person who has it, and never joined alone")
    func firstName() throws {
        let book = PeopleBook(meetings: [[Self.seen("Gil")], [Self.guest("gil.cohen@example.com")]])
        #expect(Self.names(book) == ["Gil", "Gil Cohen"])
        let suggestion = try #require(book.suggestions.first)
        #expect(suggestion.source.name == "Gil")
        #expect(suggestion.target.name == "Gil Cohen")

        let two = PeopleBook(meetings: [
            [Self.seen("Gil")], [Self.guest("gil.cohen@example.com"), Self.guest("gil.tal@example.com")],
        ])
        #expect(two.suggestions.isEmpty)
        // Two mailboxes of one company are two people.
        let mailboxes = PeopleBook(meetings: [[Self.guest("gil@example.com"), Self.guest("gil.tal@example.com")]])
        #expect(mailboxes.suggestions.isEmpty)
    }

    // MARK: - Choices

    private static let gil = [[seen("Gil")], [guest("gil.cohen@example.com")], [seen("Gil")]]

    @Test("Same Person joins; Separate takes it apart and does not ask again")
    func joinAndSeparate() throws {
        var choices = PeopleChoices()
        let before = PeopleBook(meetings: Self.gil)
        let suggestion = try #require(before.suggestions.first)
        choices.join(suggestion.source, into: suggestion.target)

        let joined = PeopleBook(meetings: Self.gil, choices: choices)
        #expect(joined.people.map(\.label) == ["Gil Cohen"])
        #expect(joined.people.first?.meetings == 3)
        #expect(joined.suggestions.isEmpty)
        #expect(joined.id("name:gil") == "gil.cohen@example.com")
        #expect(!joined.keepsNames(of: before))
        #expect(joined.keepsNames(of: joined))

        choices.separate("name:gil", from: try #require(joined.people.first))
        let apart = PeopleBook(meetings: Self.gil, choices: choices)
        #expect(Self.names(apart) == ["Gil", "Gil Cohen"])
        #expect(apart.suggestions.isEmpty)
    }

    @Test("Separate also takes apart a name that was joined without a question")
    func separateAutomaticJoin() throws {
        let meetings = [[Self.guest("ron.katz@example.com")], [Self.seen("Ron Katz")]]
        var choices = PeopleChoices()
        choices.separate("name:ron katz", from: try #require(PeopleBook(meetings: meetings).people.first))
        #expect(PeopleBook(meetings: meetings, choices: choices).people.count == 2)
    }

    @Test("Different stops the question; a later join is still possible")
    func different() throws {
        var choices = PeopleChoices()
        let suggestion = try #require(PeopleBook(meetings: Self.gil).suggestions.first)
        choices.markDifferent(suggestion.source.id, suggestion.target.id)
        #expect(PeopleBook(meetings: Self.gil, choices: choices).suggestions.isEmpty)
        choices.join(suggestion.source, into: suggestion.target)
        #expect(choices.different.isEmpty)
        #expect(PeopleBook(meetings: Self.gil, choices: choices).people.count == 1)
    }

    @Test("A join keeps the name of the person the user picked")
    func joinKeepsTargetName() throws {
        let meetings = [[Self.guest("g@one.example", "Gil")], [Self.guest("gil.cohen@two.example")]]
        let book = PeopleBook(meetings: meetings)
        var choices = PeopleChoices()
        try choices.join(
            #require(book.person(key: "g@one.example")),
            into: #require(book.person(key: "gil.cohen@two.example")),
        )
        #expect(PeopleBook(meetings: meetings, choices: choices).people.map(\.name) == ["Gil Cohen"])
    }

    @Test("A loop in a damaged file, or a join to a person who is gone, loses nobody")
    func damagedChoices() {
        var choices = PeopleChoices()
        choices.same = ["name:a b": "name:c d", "name:c d": "name:a b", "name:e f": "name:gone"]
        choices.different = [["name:a b"], []]
        let book = PeopleBook(meetings: [[Self.seen("A B"), Self.seen("C D"), Self.seen("E F")]], choices: choices)
        #expect(Set(book.people.flatMap(\.keys)) == ["name:a b", "name:c d", "name:e f"])
        #expect(book.people.count == 2)
    }

    @Test("people.json: a round trip, a file with missing keys, and a damaged file")
    func file() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(PeopleChoices.fileName)
        #expect(PeopleChoices.load(root: root).isEmpty)

        var choices = PeopleChoices()
        choices.rename("dana@example.com", to: "דנה")
        choices.markDifferent("name:b", "name:a")
        try choices.encoded().write(to: url)
        #expect(PeopleChoices.load(root: root) == choices)

        try Data(#"{"names":{"a@example.com":"A"}}"#.utf8).write(to: url)
        #expect(PeopleChoices.load(root: root).names == ["a@example.com": "A"])
        try Data("{".utf8).write(to: url)
        #expect(PeopleChoices.load(root: root).isEmpty)
    }

    // MARK: - Readers

    private static func meta(_ attendees: [[String: Any]], participants: [[String: Any]] = []) -> [String: Any] {
        ["calendar_event": ["title": "Plan", "attendees": attendees], "participants": participants]
    }

    private static func participant(_ name: String, isMe: Bool = false) -> [String: Any] {
        ["name": name, "firstSeenAt": "2026-01-01T10:00:00Z", "lastSeenAt": "2026-01-01T10:10:00Z", "isMe": isMe]
    }

    @Test("Headings and role texts that an older version saved as people are repaired")
    func repairsParticipants() {
        let meta = Self.meta([], participants: [
            Self.participant("Me Myself", isMe: true),
            Self.participant("Me Myself (Host, me, Participant ID:123456)"),
            Self.participant("Joined (2)"), Self.participant("Waiting room (1)"), Self.participant("Gil"),
        ])
        #expect(SessionFiles.participants(from: meta).map(\.name) == ["Me Myself", "Gil"])
        #expect(SessionFiles.participants(from: meta).first?.isHost == true)
        #expect(SessionFiles.people(from: meta) == ["Gil"])
    }

    @Test("The guests of a meeting get the names of the book; a name given in this meeting only stays")
    func guestsGetNames() {
        let book = PeopleBook(meetings: [[Self.guest("misha@example.com", "Michael Tal")]])
        var meta = Self.meta([
            ["email": "misha@example.com", "name": "misha@example.com"],
            ["email": "dana.levi@example.com"], ["email": "tamar@example.com"], ["email": "x42@example.com"],
        ])
        let people = SessionPeople.people(in: meta, book: book)
        #expect(people.map(\.name) == ["Michael Tal", "Dana Levi", "Tamar", ""])
        // One word made from an email is not sent to a model.
        #expect(people.compactMap(\.nameWithoutEmail) == ["Michael Tal", "Dana Levi"])

        meta[SessionPeople.editsKey] = ["renamed": ["misha@example.com": "Misha"]]
        #expect(SessionPeople.people(in: meta, book: book).first?.name == "Misha")
    }

    @Test("The MCP reader uses the names, and still finds a person by the email name")
    func storeUsesNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (id, name) in [("one", "misha@example.com"), ("two", "Michael Tal")] {
            let dir = root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let meta = Self.meta([["email": "misha@example.com", "name": name]])
            try JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent("meta.json"))
        }
        let store = SessionStore(root: root)
        for record in try store.list() + [store.session(id: "one")] {
            #expect(record.meetingPeople.map(\.name) == ["Michael Tal"])
            #expect(record.calendarAttendees.map(\.name) == ["Michael Tal"])
            #expect(record.matches(people: ["misha"], tags: []))
            #expect(record.matches(people: ["micha"], tags: []))
            #expect(!record.matches(people: ["example.com"], tags: []))
        }
    }
}
