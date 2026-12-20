import Foundation

/// Full-text search over one session: title, summary and transcript.
///
/// Matching is case- and diacritic-insensitive and looks for the query as
/// one phrase.
public enum SessionSearch {
    public enum Source: String, Sendable {
        case title
        case summary
        case transcript
    }

    /// One place the query matched, with a short piece of text around it.
    public struct Hit: Equatable, Sendable {
        public let source: Source
        public let text: String
        /// Start of the transcript line, in seconds from the recording start.
        public let start: Double?
        public let speaker: String?
    }

    public struct Result: Equatable, Sendable {
        /// The first `maxHits` hits: title, first summary line, transcript
        /// lines, other summary lines.
        public let hits: [Hit]
        /// Every match: title, summary lines and transcript lines.
        public let matchCount: Int
    }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// Characters kept on each side of a match in a snippet.
    static let snippetRadius = 80

    /// Matches in one session, or `nil` when nothing matches.
    public static func search(
        query: String,
        title: String,
        summary: String?,
        transcript: String?,
        maxHits: Int,
    ) -> Result? {
        var titleHits: [Hit] = []
        if title.range(of: query, options: options) != nil {
            titleHits.append(Hit(source: .title, text: title, start: nil, speaker: nil))
        }
        let summaryHits = (summary ?? "").components(separatedBy: .newlines).compactMap { line in
            snippet(of: line, query: query).map { Hit(source: .summary, text: $0, start: nil, speaker: nil) }
        }
        let transcriptHits = parsedIfMatchable(transcript, query: query).compactMap { line in
            snippet(of: line.text, query: query).map { text in
                Hit(source: .transcript, text: text, start: line.start, speaker: line.speaker)
            }
        }
        // Title, one summary line, then transcript lines (they carry
        // timestamps), then the other summary lines.
        let ordered = titleHits + summaryHits.prefix(1) + transcriptHits + summaryHits.dropFirst()
        guard !ordered.isEmpty else { return nil }
        return Result(hits: Array(ordered.prefix(maxHits)), matchCount: ordered.count)
    }

    /// The parsed transcript, or no lines when the raw text can't match.
    ///
    /// Parsing is the slow part of a search. Parsing only removes Whisper
    /// tokens, joins wrapped lines and collapses spaces, so it never joins
    /// the letters of one word: when the query's longest word is not in the
    /// raw text, no parsed line can contain the query.
    static func parsedIfMatchable(_ transcript: String?, query: String) -> [TranscriptLine] {
        guard let transcript else { return [] }
        let longestWord = query.components(separatedBy: .whitespaces).max { $0.count < $1.count }
        if let longestWord, transcript.range(of: longestWord, options: options) == nil { return [] }
        return TranscriptParser.parse(transcript)
    }

    /// `text` cut to `snippetRadius` characters around the first match, with
    /// "…" where it was cut. `nil` when `query` isn't in `text`.
    static func snippet(of text: String, query: String) -> String? {
        guard let match = text.range(of: query, options: options) else { return nil }
        let start = text.index(match.lowerBound, offsetBy: -snippetRadius, limitedBy: text.startIndex)
            ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: snippetRadius, limitedBy: text.endIndex)
            ?? text.endIndex
        let body = text[start..<end].trimmingCharacters(in: .whitespaces)
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        return prefix + body + suffix
    }
}
