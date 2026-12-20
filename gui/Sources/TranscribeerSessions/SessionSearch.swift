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
        let transcriptHits = transcriptHits(transcript, query: query)
        // Title, one summary line, then transcript lines (they carry
        // timestamps), then the other summary lines.
        let ordered = titleHits + summaryHits.prefix(1) + transcriptHits + summaryHits.dropFirst()
        guard !ordered.isEmpty else { return nil }
        return Result(hits: Array(ordered.prefix(maxHits)), matchCount: ordered.count)
    }

    /// Matches in the transcript. A transcript without `[MM:SS -> MM:SS]`
    /// lines (plain text, an old or hand-made file) is searched as
    /// `get_meeting` shows it: one cleaned text, with no timestamp or speaker.
    static func transcriptHits(_ transcript: String?, query: String) -> [Hit] {
        guard let transcript, mayContain(transcript, query: query) else { return [] }
        let lines = TranscriptParser.parse(transcript)
        if lines.isEmpty {
            let cleaned = TranscriptParser.sanitize(transcript)
            return snippets(of: cleaned, query: query).map { text in
                Hit(source: .transcript, text: text, start: nil, speaker: nil)
            }
        }
        return lines.compactMap { line in
            snippet(of: line.text, query: query).map { text in
                Hit(source: .transcript, text: text, start: line.start, speaker: line.speaker)
            }
        }
    }

    /// `false` when the raw text can't match, so the slow parse is skipped.
    ///
    /// Parsing and cleaning only remove Whisper tokens, join wrapped lines
    /// and collapse spaces, so they never join the letters of one word: when
    /// the query's longest word is not in the raw text, no line can match.
    static func mayContain(_ transcript: String, query: String) -> Bool {
        guard let longestWord = query.components(separatedBy: .whitespaces).max(by: { $0.count < $1.count })
        else { return true }
        return transcript.range(of: longestWord, options: options) != nil
    }

    /// One snippet per match in `text`.
    static func snippets(of text: String, query: String) -> [String] {
        var found: [String] = []
        var searchRange = text.startIndex..<text.endIndex
        while let match = text.range(of: query, options: options, range: searchRange) {
            found.append(snippet(of: text, around: match))
            searchRange = match.upperBound..<text.endIndex
        }
        return found
    }

    /// `text` cut to `snippetRadius` characters around the first match, with
    /// "…" where it was cut. `nil` when `query` isn't in `text`.
    static func snippet(of text: String, query: String) -> String? {
        text.range(of: query, options: options).map { snippet(of: text, around: $0) }
    }

    private static func snippet(of text: String, around match: Range<String.Index>) -> String {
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
