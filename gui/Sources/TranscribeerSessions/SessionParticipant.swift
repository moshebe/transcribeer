import Foundation

/// A single meeting participant observed during a recording session.
///
/// Persisted as one entry in `meta.json`'s `participants` array. The flags
/// reflect whether the participant was **ever** seen with that role during
/// the meeting — they are OR-ed across observations, never cleared.
public struct SessionParticipant: Equatable, Sendable {
    public let name: String
    public let firstSeenAt: Date
    public let lastSeenAt: Date
    public let isMe: Bool
    public let isHost: Bool
    public let isCoHost: Bool
    public let isGuest: Bool

    /// Build a new participant observed right now. Convenience for the
    /// recorder — both timestamps collapse to `observedAt`.
    public init(
        name: String,
        observedAt: Date,
        isMe: Bool = false,
        isHost: Bool = false,
        isCoHost: Bool = false,
        isGuest: Bool = false,
    ) {
        self.init(
            name: name,
            firstSeenAt: observedAt,
            lastSeenAt: observedAt,
            isMe: isMe,
            isHost: isHost,
            isCoHost: isCoHost,
            isGuest: isGuest,
        )
    }

    public init(
        name: String,
        firstSeenAt: Date,
        lastSeenAt: Date,
        isMe: Bool,
        isHost: Bool,
        isCoHost: Bool,
        isGuest: Bool,
    ) {
        self.name = name
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.isMe = isMe
        self.isHost = isHost
        self.isCoHost = isCoHost
        self.isGuest = isGuest
    }

    /// Merge a newer observation into this record:
    /// - keep the earlier `firstSeenAt`,
    /// - take the later `lastSeenAt`,
    /// - OR-accumulate role flags (host/guest/me/co-host never "downgrade").
    public func merged(with observation: Self) -> Self {
        Self(
            name: name,
            firstSeenAt: min(firstSeenAt, observation.firstSeenAt),
            lastSeenAt: max(lastSeenAt, observation.lastSeenAt),
            isMe: isMe || observation.isMe,
            isHost: isHost || observation.isHost,
            isCoHost: isCoHost || observation.isCoHost,
            isGuest: isGuest || observation.isGuest,
        )
    }

    /// The participant with the name of the same person in `book`.
    public func named(by book: PeopleBook?) -> Self {
        guard let name = book?.name(of: PersonRef(name: name))?.text, name != self.name else { return self }
        return with(name: name)
    }

    /// Without role texts in the name; `nil` for a heading of the Zoom list.
    var repaired: Self? {
        let label = ZoomLabel(name)
        guard !label.isHeading, !label.name.isEmpty else { return nil }
        if label.name == name { return self }
        return with(name: label.name, roles: label)
    }

    private func with(name: String, roles: ZoomLabel? = nil) -> Self {
        Self(
            name: name,
            firstSeenAt: firstSeenAt,
            lastSeenAt: lastSeenAt,
            isMe: isMe || roles?.isMe == true,
            isHost: isHost || roles?.isHost == true,
            isCoHost: isCoHost || roles?.isCoHost == true,
            isGuest: isGuest || roles?.isGuest == true,
        )
    }

    // MARK: - meta.json (de)serialization

    public init?(dict: [String: Any]) {
        guard let name = dict["name"] as? String, !name.isEmpty else { return nil }
        // A participant without timestamps isn't useful for history ordering
        // — skip it rather than silently fabricating `.distantPast`.
        guard let firstSeen = SessionFiles.parseDate(dict["firstSeenAt"]),
              let lastSeen = SessionFiles.parseDate(dict["lastSeenAt"])
        else { return nil }
        self.init(
            name: name,
            firstSeenAt: firstSeen,
            lastSeenAt: lastSeen,
            isMe: dict["isMe"] as? Bool ?? false,
            isHost: dict["isHost"] as? Bool ?? false,
            isCoHost: dict["isCoHost"] as? Bool ?? false,
            isGuest: dict["isGuest"] as? Bool ?? false,
        )
    }

    public func dict(using formatter: ISO8601DateFormatter) -> [String: Any] {
        [
            "name": name,
            "firstSeenAt": formatter.string(from: firstSeenAt),
            "lastSeenAt": formatter.string(from: lastSeenAt),
            "isMe": isMe,
            "isHost": isHost,
            "isCoHost": isCoHost,
            "isGuest": isGuest,
        ]
    }
}
