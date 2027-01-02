import Foundation

/// A readable name from an email address: `dana.levi@example.com` is "Dana Levi".
/// Used only when no meeting gives the person's real name.
public enum EmailName {
    /// Addresses of a group or a service, not of a person.
    private static let roleWords: Set<String> = [
        "admin", "all", "calendar", "contact", "dev", "events", "group", "hello", "help", "hr", "info", "it",
        "mail", "marketing", "meeting", "meetings", "no", "noreply", "office", "ops", "reply", "room", "sales",
        "security", "support", "team",
    ]

    /// `nil` when the address does not look like a person's name.
    public static func readable(_ email: String) -> String? {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].hasSuffix("calendar.google.com") else { return nil }
        let local = parts[0].prefix { $0 != "+" }
        let words = local.split(whereSeparator: { ".-_".contains($0) })
        guard (1...3).contains(words.count),
              words.allSatisfy({ $0.allSatisfy(\.isLetter) }),
              words.contains(where: { $0.count > 1 }),
              !words.contains(where: { roleWords.contains($0.lowercased()) })
        else { return nil }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}
