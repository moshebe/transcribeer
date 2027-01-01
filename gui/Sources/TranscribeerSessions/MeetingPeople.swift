import Foundation

/// One person of a meeting as tools outside the app see it: the MCP server
/// and `index.jsonl`.
///
/// `from` says how the app knows the person:
/// - `seen`: in the call (a participant the recorder saw),
/// - `invited`: a calendar guest only. An invited person may not have joined.
/// - `added`: the user added the name on the session page.
public struct MeetingPerson: Equatable, Sendable {
    public enum Source: String, Sendable {
        case seen
        case invited
        case added
    }

    /// The name, else the email when the calendar has no name.
    public let name: String
    public let source: Source
    /// The user. Only a seen person can be the user: the calendar list
    /// leaves the user out.
    public let isMe: Bool

    public init(name: String, source: Source, isMe: Bool = false) {
        self.name = name
        self.source = source
        self.isMe = isMe
    }

    /// As JSON: `name`, `from`, and `me: true` for the user only.
    public var jsonObject: [String: Any] {
        var item: [String: Any] = ["name": name, "from": source.rawValue]
        if isMe { item["me"] = true }
        return item
    }

    /// Whether `query` is part of the name, without case and accents.
    public func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }
        return name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

public extension SessionRecord {
    /// Seen people first (the user included), then the invited guests with
    /// the user's edits, then the people the user added. A person who was
    /// seen and invited appears once, as `seen`. An email appears only when
    /// the guest has no name.
    var meetingPeople: [MeetingPerson] {
        var keys: Set<String> = []
        var people: [MeetingPerson] = []
        func add(_ name: String, _ source: MeetingPerson.Source, isMe: Bool = false) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  keys.insert(trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
                  .inserted
            else { return }
            people.append(MeetingPerson(name: trimmed, source: source, isMe: isMe))
        }
        for participant in participants {
            add(participant.name, .seen, isMe: participant.isMe)
        }
        for person in invited {
            add(person.nameWithoutEmail ?? person.email ?? "", person.isAdded ? .added : .invited)
        }
        return people
    }

    /// Whether every entry of `people` matches a person and every entry of
    /// `tags` is a tag. Empty lists match every meeting.
    func matches(people queries: [String], tags wanted: [String]) -> Bool {
        let people = queries.isEmpty ? [] : meetingPeople
        return queries.allSatisfy { query in people.contains { $0.matches(query) } }
            && wanted.allSatisfy(tags.contains)
    }
}
