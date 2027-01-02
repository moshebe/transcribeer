import Foundation

/// One person as a meeting names them: a calendar guest (an email, often with
/// no name), a participant seen in the call, or a person the user added.
/// `PeopleBook` finds which of them are the same person.
public struct PersonRef: Hashable, Sendable {
    public let name: String?
    /// Lowercased.
    public let email: String?

    /// Calendars often repeat the email as the name. That is not a name.
    public init(name: String?, email: String? = nil) {
        let name = Self.clean(name).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let email = Self.clean(email)?.lowercased()
        if let name, name.contains("@") {
            self.name = nil
            self.email = email ?? name.lowercased()
        } else {
            self.name = name
            self.email = email
        }
    }

    /// The email, else the name without case and accents. `nil` for a blank person.
    public var key: String? {
        email ?? name.map(Self.nameKey)
    }

    public static func nameKey(_ name: String) -> String { "name:" + fold(name) }

    static func fold(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func clean(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

public extension PersonRef {
    /// The people of a session: participants seen in the call (the user not
    /// counted), then the invited people with the user's edits. Each once.
    static func all(in meta: [String: Any]) -> [PersonRef] {
        let seen = SessionFiles.participants(from: meta).filter { !$0.isMe }.map { PersonRef(name: $0.name) }
        let invited = SessionPeople.people(in: meta).map { PersonRef(name: $0.name, email: $0.email) }
        var keys: Set<String> = []
        return (seen + invited).filter { ref in ref.key.map { keys.insert($0).inserted } ?? false }
    }
}
