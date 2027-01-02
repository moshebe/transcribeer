import Foundation

/// The people invited to a session: the calendar event's guests with the
/// user's own edits on top.
///
/// The edits (`people_edits` in `meta.json`) are stored apart from the event,
/// so a later match (another event, or the same one again) keeps them. An edit
/// names a guest by key: the email when there is one, else the name.
/// The calendar shows who was invited, not who joined, so the app labels
/// these people "Invited" and keeps them apart from `participants`.
public enum SessionPeople {
    public static let editsKey = "people_edits"

    /// One calendar guest as `meta.json` stores it.
    public struct Guest: Equatable, Sendable {
        public let name: String?
        public let email: String?
        public let status: String?

        public init(name: String?, email: String?, status: String?) {
            self.name = name
            self.email = email
            self.status = status
        }
    }

    /// The user's changes to the guest list.
    public struct Edits: Equatable, Sendable {
        /// Names the user added, in the order added.
        public var added: [String] = []
        /// Keys of guests the user removed.
        public var removed: [String] = []
        /// Key of a guest to the name the user gave it.
        public var renamed: [String: String] = [:]

        public init(added: [String] = [], removed: [String] = [], renamed: [String: String] = [:]) {
            self.added = added
            self.removed = removed
            self.renamed = renamed
        }

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty && renamed.isEmpty }

        public init(dict: [String: Any]) {
            added = (dict["added"] as? [String] ?? []).filter { !$0.isEmpty }
            removed = dict["removed"] as? [String] ?? []
            renamed = dict["renamed"] as? [String: String] ?? [:]
        }

        public var dict: [String: Any] {
            ["added": added, "removed": removed, "renamed": renamed]
        }
    }

    /// One person as the page, the summary and the MCP server show it.
    public struct Person: Equatable, Sendable, Identifiable {
        /// Stable across matches: `Guest` key, or `added:<name>` for a person the user added.
        public let key: String
        /// The user's name for the person, else the calendar name. Can be empty
        /// when the calendar has only an email.
        public let name: String
        public let email: String?
        /// The guest's answer (`accepted`, `declined`, ...). `nil` for added people.
        public let status: String?
        public let isOrganizer: Bool
        public let isAdded: Bool
        /// The name comes from the email only (`EmailName`).
        public var isNameGuess = false

        public var id: String { key }

        /// A name safe to send to a model: never an email address. One word
        /// made from an email is left out too: `dlevi@` is not a name.
        public var nameWithoutEmail: String? {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if isNameGuess, !trimmed.contains(" ") { return nil }
            return trimmed.isEmpty || trimmed.contains("@") ? nil : trimmed
        }
    }

    public static let addedPrefix = "added:"

    /// The key an edit uses for `guest`.
    public static func key(email: String?, name: String?) -> String {
        if let email, !email.isEmpty { return email.lowercased() }
        return (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The guests minus removed ones, with the user's names, then the added people.
    public static func resolve(
        guests: [Guest],
        organizerEmail: String?,
        edits: Edits,
    ) -> [Person] {
        let removed = Set(edits.removed)
        let organizer = organizerEmail?.lowercased()
        var seen = Set<String>()
        var people: [Person] = []
        for guest in guests {
            let key = key(email: guest.email, name: guest.name)
            guard !key.isEmpty, !removed.contains(key), seen.insert(key).inserted else { continue }
            people.append(Person(
                key: key,
                name: edits.renamed[key] ?? guest.name ?? "",
                email: guest.email,
                status: guest.status,
                isOrganizer: organizer != nil && guest.email?.lowercased() == organizer,
                isAdded: false,
            ))
        }
        for name in edits.added where seen.insert(addedPrefix + name.lowercased()).inserted {
            people.append(Person(
                key: addedPrefix + name.lowercased(),
                name: name,
                email: nil,
                status: nil,
                isOrganizer: false,
                isAdded: true,
            ))
        }
        return people
    }

    /// The guests of `meta.json`'s `calendar_event`.
    public static func guests(in meta: [String: Any]) -> [Guest] {
        let event = meta["calendar_event"] as? [String: Any]
        return (event?["attendees"] as? [[String: Any]] ?? []).map { attendee in
            Guest(
                name: attendee["name"] as? String,
                email: attendee["email"] as? String,
                status: attendee["status"] as? String,
            )
        }
    }

    public static func edits(in meta: [String: Any]) -> Edits {
        (meta[editsKey] as? [String: Any]).map(Edits.init(dict:)) ?? Edits()
    }

    /// The people of a session as stored in its `meta.json`. With a `book`,
    /// a guest gets the name that other meetings or the user gave; a name the
    /// user gave in this meeting only stays.
    public static func people(in meta: [String: Any], book: PeopleBook? = nil) -> [Person] {
        let event = meta["calendar_event"] as? [String: Any]
        let edits = edits(in: meta)
        let people = resolve(
            guests: guests(in: meta),
            organizerEmail: event?["organizer"] as? String,
            edits: edits,
        )
        guard let book else { return people }
        return people.map { person in
            guard edits.renamed[person.key] == nil,
                  let known = book.name(of: PersonRef(name: person.name, email: person.email))
            else { return person }
            return Person(
                key: person.key,
                name: known.text,
                email: person.email,
                status: person.status,
                isOrganizer: person.isOrganizer,
                isAdded: person.isAdded,
                isNameGuess: known.isGuess,
            )
        }
    }
}
