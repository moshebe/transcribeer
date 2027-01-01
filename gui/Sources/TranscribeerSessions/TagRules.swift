import Foundation

/// What the tag rules look at in one session.
public struct TagRuleInput: Equatable, Sendable {
    public var title: String
    public var eventTitle: String?
    /// People seen in the call, the user not counted.
    public var otherParticipants: Int
    /// Invitees of the calendar event. The event never lists the user.
    public var otherAttendees: Int

    public init(title: String, eventTitle: String? = nil, otherParticipants: Int = 0, otherAttendees: Int = 0) {
        self.title = title
        self.eventTitle = eventTitle
        self.otherParticipants = otherParticipants
        self.otherAttendees = otherAttendees
    }

    public init(meta: [String: Any]) {
        let event = meta["calendar_event"] as? [String: Any]
        self.init(
            title: meta["name"] as? String ?? "",
            eventTitle: event?["title"] as? String,
            otherParticipants: SessionFiles.participants(from: meta).filter { !$0.isMe }.count,
            otherAttendees: (event?["attendees"] as? [Any])?.count ?? 0,
        )
    }
}

/// Local rules that tag a session. No AI and no network.
///
/// | Tag | Rule |
/// |---|---|
/// | `1:1` | Exactly one other person was seen in the call. With nobody seen: exactly one other attendee. |
/// | Other built-in tags | A word from the tag's word list is in the title or the event title. |
public struct TagRules: Equatable, Sendable, Codable {
    public static let oneOnOne = "1:1"

    /// Word list of each word-rule tag. The user edits the lists.
    public var words: [String: [String]]

    public init(words: [String: [String]] = Self.defaultWords) {
        self.words = words
    }

    /// English and Hebrew words. A Hebrew word also matches with one prefix
    /// letter (ה, ו, ב, ל, מ, ש, כ) in front of it.
    public static let defaultWords: [String: [String]] = [
        "Interview": ["interview", "candidate", "ראיון", "ראיון עבודה", "מועמד", "מועמדת"],
        "Directors": ["board", "directors", "board meeting", "דירקטוריון", "ישיבת הנהלה", "הנהלה"],
        "Customer": ["customer", "client", "לקוח", "לקוחה", "לקוחות"],
        "Team sync": ["sync", "standup", "stand-up", "daily", "team meeting", "ישיבת צוות", "פגישת צוות", "דיילי"],
    ]

    /// Tags with a word list, in the built-in order, then the others by name.
    public var wordTags: [String] {
        let builtIn = SessionTags.builtIn.filter { words[$0] != nil }
        let others = words.keys.filter { !SessionTags.builtIn.contains($0) }.sorted()
        return builtIn + others
    }

    /// The tags the rules give for `input`, in the built-in order.
    public func tags(for input: TagRuleInput) -> [String] {
        var result: [String] = []
        let isOneOnOne = input.otherParticipants > 0
            ? input.otherParticipants == 1
            : input.otherAttendees == 1
        if isOneOnOne { result.append(Self.oneOnOne) }
        let texts = [input.title, input.eventTitle ?? ""].filter { !$0.isEmpty }
        for tag in wordTags {
            let list = words[tag] ?? []
            if list.contains(where: { word in texts.contains { Self.contains(word: word, in: $0) } }) {
                result.append(tag)
            }
        }
        return result
    }

    // MARK: - Word match

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    private static let hebrewPrefixes: Set<Character> = ["ה", "ו", "ב", "ל", "מ", "ש", "כ"]

    /// `true` when `word` is in `text` as a whole word: no letter or digit
    /// right before or after it. Case and accents don't count.
    public static func contains(word: String, in text: String) -> Bool {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return false }
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: word, options: options, range: searchRange) {
            if isBoundary(before: found.lowerBound, in: text), isBoundary(after: found.upperBound, in: text) {
                return true
            }
            searchRange = text.index(after: found.lowerBound)..<text.endIndex
        }
        return false
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func isBoundary(before index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text.index(before: index)
        guard isWordCharacter(text[previous]) else { return true }
        // One Hebrew prefix letter at the start of a word: "והלקוח" no, "ללקוח" yes.
        guard hebrewPrefixes.contains(text[previous]) else { return false }
        return previous == text.startIndex || !isWordCharacter(text[text.index(before: previous)])
    }

    private static func isBoundary(after index: String.Index, in text: String) -> Bool {
        index == text.endIndex || !isWordCharacter(text[index])
    }
}
