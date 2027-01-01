import Foundation

/// Search for several words in one session, for `match: all` and
/// `match: any`. The phrase search in `SessionSearch.search` is unchanged.
///
/// A query word matches a word of the text when:
/// - the text word starts with it, so "budget" finds "budgets" and "ספר"
///   finds "ספרים";
/// - or the text word starts with it after one to three Hebrew prefix
///   letters (ו ה ב כ ל מ ש), so "תקציב" finds "והתקציב". Type a Hebrew word
///   without its prefix letters: the query word itself is not cut.
///
/// Before the compare, both sides lose case, accents, Hebrew points
/// (niqqud and cantillation) and quote marks (so צה"ל is צהל), and the
/// Hebrew final letters ך ם ן ף ץ count as כ מ נ פ צ. A query word needs two
/// or more letters; shorter words are ignored. There is no stemming: "ran"
/// does not find "run".
public extension SessionSearch {
    enum WordMode: String, Sendable {
        /// Every query word is somewhere in the session: title, summary or
        /// transcript. The words can be in different parts.
        case all
        /// One query word or more is in the session.
        case any
    }

    /// One query word: as typed, and in the form the compare uses.
    struct QueryWord: Equatable, Sendable {
        public let text: String
        let folded: String
    }

    struct WordResult: Equatable, Sendable {
        /// The first `maxHits` hits: title, best summary line, transcript
        /// lines, other summary lines. Inside the summary and the
        /// transcript, lines with more of the words come first, then
        /// lines in their order.
        public let hits: [Hit]
        /// Title, summary lines and transcript lines with a query word.
        public let matchCount: Int
        /// The query words found in the session, in query order.
        public let matchedWords: [String]
        /// The most query words in one line: the title, one summary line or
        /// one transcript line.
        public let mostWordsInOneLine: Int
    }

    /// Prefix letters that Hebrew writes on the front of a word: and, the,
    /// in, as, to, from, that.
    internal static let hebrewPrefixLetters: Set<Character> = ["ו", "ה", "ב", "כ", "ל", "מ", "ש"]
    internal static let maxPrefixLetters = 3
    static let minWordLength = 2

    /// The words of `query` that can match, without repeats.
    static func queryWords(_ query: String) -> [QueryWord] {
        var seen: Set<String> = []
        return WordFolding.tokens(in: query).compactMap { token in
            guard token.folded.count >= minWordLength, seen.insert(token.folded).inserted else { return nil }
            return QueryWord(text: String(query[token.range]), folded: token.folded)
        }
    }

    /// The words to find and how many of them a session needs.
    struct WordQuery: Sendable {
        public let words: [QueryWord]
        public let mode: WordMode

        /// The words of `text` that can match, without repeats.
        public init(_ text: String, mode: WordMode) {
            words = SessionSearch.queryWords(text)
            self.mode = mode
        }
    }

    /// Matches of the query words in one session, or `nil` when the
    /// session doesn't match in the query's mode.
    static func search(
        _ query: WordQuery,
        title: String,
        summary: String?,
        transcript: String?,
        maxHits: Int,
    ) -> WordResult? {
        let words = query.words
        guard !words.isEmpty else { return nil }
        let title = lineMatch(title, words: words).map { [$0.hit(.title, start: nil, speaker: nil)] } ?? []
        let summary = (summary ?? "").components(separatedBy: .newlines).compactMap { line in
            lineMatch(line, words: words).map { $0.hit(.summary, start: nil, speaker: nil) }
        }
        let transcript = transcriptMatches(transcript, words: words)
        let all = title + summary + transcript
        var found = IndexSet()
        for match in all { found.formUnion(match.words) }
        switch query.mode {
        case .all: guard found.count == words.count else { return nil }
        case .any: guard !found.isEmpty else { return nil }
        }
        let bestSummary = byWordCount(summary)
        let ordered: [WordHit] = title + Array(bestSummary.prefix(1)) + byWordCount(transcript)
            + Array(bestSummary.dropFirst())
        return WordResult(
            hits: ordered.prefix(maxHits).map(\WordHit.hit),
            matchCount: ordered.count,
            matchedWords: found.map { words[$0].text },
            mostWordsInOneLine: all.map(\WordHit.words.count).max() ?? 0,
        )
    }

    // MARK: - Lines

    /// A line with the query words it holds.
    internal struct WordHit {
        let hit: Hit
        let words: IndexSet
    }

    /// The query words in one line and where the first of them starts.
    private struct LineMatch {
        let text: String
        let words: IndexSet
        let first: Range<String.Index>

        func hit(_ source: Source, start: Double?, speaker: String?) -> WordHit {
            let snippet = SessionSearch.snippet(of: text, around: first)
            return WordHit(hit: Hit(source: source, text: snippet, start: start, speaker: speaker), words: words)
        }
    }

    private static func lineMatch(_ text: String, words: [QueryWord]) -> LineMatch? {
        var found = IndexSet()
        var first: Range<String.Index>?
        for token in WordFolding.tokens(in: text) {
            for (index, word) in words.enumerated() where !found.contains(index) && matches(token.folded, word.folded) {
                found.insert(index)
                if first == nil { first = token.range }
            }
            if found.count == words.count { break }
        }
        guard let first else { return nil }
        return LineMatch(text: text, words: found, first: first)
    }

    /// Whether the text word `token` starts with `word`, after no prefix
    /// letters or up to three Hebrew ones.
    static func matches(_ token: String, _ word: String) -> Bool {
        if token.hasPrefix(word) { return true }
        var rest = Substring(token)
        for _ in 0..<maxPrefixLetters {
            guard let letter = rest.first, hebrewPrefixLetters.contains(letter) else { return false }
            rest = rest.dropFirst()
            if rest.hasPrefix(word) { return true }
        }
        return false
    }

    /// Transcript lines with a query word. As in the phrase search, a
    /// transcript without `[MM:SS -> MM:SS]` lines is one cleaned text with
    /// no timestamp or speaker.
    private static func transcriptMatches(_ transcript: String?, words: [QueryWord]) -> [WordHit] {
        guard let transcript else { return [] }
        // A text word that matches holds the query word, and the fold works
        // letter by letter, so a fold of the whole text without a query word
        // can't match: skip the slow parse.
        let whole = WordFolding.fold(transcript)
        guard words.contains(where: { whole.contains($0.folded) }) else { return [] }
        let lines = TranscriptParser.parse(transcript)
        if lines.isEmpty {
            return lineMatch(TranscriptParser.sanitize(transcript), words: words)
                .map { [$0.hit(.transcript, start: nil, speaker: nil)] } ?? []
        }
        return lines.compactMap { line in
            lineMatch(line.text, words: words).map { $0.hit(.transcript, start: line.start, speaker: line.speaker) }
        }
    }

    /// Lines with more of the words first; lines with the same count keep
    /// their order.
    private static func byWordCount(_ hits: [WordHit]) -> [WordHit] {
        hits.enumerated()
            .sorted { lhs, rhs in
                lhs.element.words.count == rhs.element.words.count
                    ? lhs.offset < rhs.offset
                    : lhs.element.words.count > rhs.element.words.count
            }
            .map(\.element)
    }
}

// MARK: - Folding

/// Splits text into words and folds each word for the compare. Works one
/// Unicode scalar at a time, so the fold of a word is always a piece of the
/// fold of the text around it.
enum WordFolding {
    struct Token {
        let range: Range<String.Index>
        let folded: String
    }

    /// ' " ׳ ״ ’ ‘ and the like: kept inside a word, then dropped.
    private static let quotes: Set<UInt32> = [0x27, 0x22, 0x5F3, 0x5F4, 0x2018, 0x2019, 0x201C, 0x201D, 0x60]

    /// ך ם ן ף ץ → כ מ נ פ צ.
    private static let finals: [UInt32: UInt32] = [0x5DA: 0x5DB, 0x5DD: 0x5DE, 0x5DF: 0x5E0, 0x5E3: 0x5E4, 0x5E5: 0x5E6]

    /// The words of `text` with their ranges. A word with nothing left after
    /// the fold (only quote marks) is skipped.
    static func tokens(in text: String) -> [Token] {
        var tokens: [Token] = []
        let scalars = text.unicodeScalars
        var start: String.Index?
        var folded = ""
        var index = scalars.startIndex
        func close(at end: String.Index) {
            if let start, !folded.isEmpty { tokens.append(Token(range: start..<end, folded: folded)) }
            start = nil
            folded = ""
        }
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if isWordPart(scalar) {
                if start == nil { start = index }
                fold(scalar, into: &folded)
            } else {
                close(at: index)
            }
            index = scalars.index(after: index)
        }
        close(at: scalars.endIndex)
        return tokens
    }

    /// `text` folded, with a space for every scalar that is not part of a word.
    static func fold(_ text: String) -> String {
        var result = ""
        result.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if isWordPart(scalar) {
                fold(scalar, into: &result)
            } else {
                result.unicodeScalars.append(" ")
            }
        }
        return result
    }

    private static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            let value = scalar.value
            return (0x30...0x39).contains(value) || (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
                || quotes.contains(value)
        }
        if quotes.contains(scalar.value) { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }

    /// Appends the folded form of one word scalar: marks and quotes give
    /// nothing, Hebrew letters map straight, anything else goes through the
    /// case and accent fold.
    private static func fold(_ scalar: Unicode.Scalar, into result: inout String) {
        let value = scalar.value
        if quotes.contains(value) { return }
        if scalar.isASCII {
            let lower = (0x41...0x5A).contains(value) ? Unicode.Scalar(value + 0x20) : nil
            result.unicodeScalars.append(lower ?? scalar)
            return
        }
        if (0x5D0...0x5EA).contains(value) {
            result.unicodeScalars.append(finals[value].flatMap(Unicode.Scalar.init) ?? scalar)
            return
        }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return
        default: break
        }
        let folded = String(scalar).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        for part in folded.unicodeScalars {
            switch part.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: result.unicodeScalars.append(part)
            }
        }
    }
}
