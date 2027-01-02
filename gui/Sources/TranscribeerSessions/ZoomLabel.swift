import Foundation

/// The text Zoom shows for one row of its participants list, read into a
/// name and roles.
///
/// Accepts formats like:
/// - `"Alice Smith"`
/// - `"Alice Smith (me)"`
/// - `"Alice Smith (Host, me)"`
/// - `"Alice Smith (Co-host)"`
/// - `"Bob External (Guest)"`
/// - `"Alice Smith (Host, me) (Speaking)"`
/// - `"Alice Smith (Host, me, Participant ID:123456)"`
///
/// A trailing `(…)` group is only stripped when **every** token inside is a
/// recognized Zoom role tag. Unknown tags are treated as part of the user's
/// display name (e.g. `"Dr. Smith (PhD)"` stays intact).
public struct ZoomLabel: Equatable, Sendable {
    public private(set) var name: String
    public private(set) var isMe = false
    public private(set) var isHost = false
    public private(set) var isCoHost = false
    public private(set) var isGuest = false
    public private(set) var isSpeaking = false
    /// A heading of the list with its count ("Joined (2)"), not a person.
    public private(set) var isHeading = false

    private static let headings: Set<String> = [
        "joined", "not joined", "waiting room", "in the meeting", "in meeting", "invited", "panelists", "attendees",
        "participants",
    ]

    public init(_ raw: String) {
        name = raw.trimmingCharacters(in: .whitespaces)
        isHeading = Self.isHeading(name)
        // Strip trailing "(…)" groups right-to-left while they are pure role groups.
        for _ in 0..<4 {
            guard name.hasSuffix(")"), let open = name.lastIndex(of: "("), open > name.startIndex else { break }
            let inner = name[name.index(after: open)..<name.index(before: name.endIndex)]
            var next = self
            guard next.apply(inner) else { break }
            next.name = String(name[..<open]).trimmingCharacters(in: .whitespaces)
            self = next
        }
    }

    /// `false` when a token in `group` is not a known role.
    private mutating func apply(_ group: Substring) -> Bool {
        let tokens = group.split(separator: ",")
        guard !tokens.isEmpty else { return false }
        for token in tokens {
            switch token.trimmingCharacters(in: .whitespaces).lowercased() {
            case "me": isMe = true
            case "host": isHost = true
            case "co-host", "cohost": isCoHost = true
            case "guest": isGuest = true
            case "speaking": isSpeaking = true
            case let text where Self.isParticipantID(text): continue
            default: return false
            }
        }
        return true
    }

    private static func isParticipantID(_ text: String) -> Bool {
        guard text.hasPrefix("participant id") else { return false }
        let rest = text.dropFirst("participant id".count).filter { !$0.isWhitespace && $0 != ":" }
        return !rest.isEmpty && rest.allSatisfy(\.isNumber)
    }

    private static func isHeading(_ text: String) -> Bool {
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return false }
        let count = text[text.index(after: open)...].dropLast()
        return !count.isEmpty && count.allSatisfy(\.isNumber)
            && headings.contains(text[..<open].trimmingCharacters(in: .whitespaces).lowercased())
    }
}
