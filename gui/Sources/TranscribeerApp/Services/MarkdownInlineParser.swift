import Foundation

/// Finds inline Markdown styles in one line for the summary editor: code,
/// links, bold, italic and strikethrough. It only marks ranges; it never
/// changes the text. Code spans win over every other style, and links win
/// over emphasis marks inside their address.
enum MarkdownInlineParser {
    typealias Span = MarkdownEditorAnalysis.Span

    private struct Rule {
        let regex: NSRegularExpression?
        let style: MarkdownEditorAnalysis.InlineStyle
        /// Length of the markup on each side of the styled text.
        let markup: Int

        init(_ pattern: String, _ style: MarkdownEditorAnalysis.InlineStyle, markup: Int) {
            regex = try? NSRegularExpression(pattern: pattern)
            self.style = style
            self.markup = markup
        }
    }

    private static let code = try? NSRegularExpression(pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let link = try? NSRegularExpression(pattern: #"\[([^\]\n]+)\]\(([^)\s]+)\)"#)
    private static let autolink = try? NSRegularExpression(pattern: #"<?https?://[^\s>)]+>?"#)

    private static let emphasis: [Rule] = [
        Rule(#"(\*\*\*|___)(?=\S)(.+?)(?<=\S)\1"#, .boldItalic, markup: 3),
        Rule(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#, .bold, markup: 2),
        Rule(#"(?<![\*\w])(\*)(?=[^\s*])(.+?)(?<=[^\s*])\*(?![\*\w])"#, .italic, markup: 1),
        Rule(#"(?<![_\w])(_)(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])"#, .italic, markup: 1),
        Rule(#"(~~)(?=\S)(.+?)(?<=\S)~~"#, .strike, markup: 2),
    ]

    static func spans(in source: NSString, range: NSRange) -> [Span] {
        guard range.length > 0 else { return [] }
        var spans: [Span] = []
        var taken: [NSRange] = []
        func isFree(_ candidate: NSRange) -> Bool {
            !taken.contains { NSIntersectionRange($0, candidate).length > 0 }
        }
        for match in matches(code, in: source, range: range) {
            let ticks = match.range(at: 1).length
            spans.append(contentsOf: wrapped(match.range, markup: ticks, style: .code))
            taken.append(match.range)
        }
        for match in matches(link, in: source, range: range) where isFree(match.range) {
            spans.append(contentsOf: linkSpans(match))
            taken.append(match.range)
        }
        for match in matches(autolink, in: source, range: range) where isFree(match.range) {
            spans.append(Span(range: match.range, style: .linkAddress))
            taken.append(match.range)
        }
        for rule in emphasis {
            for match in matches(rule.regex, in: source, range: range) where isFree(match.range) {
                spans.append(contentsOf: wrapped(match.range, markup: rule.markup, style: rule.style))
                // Nested emphasis (`**bold _and italic_**`) may overlap; only
                // code and links block it.
            }
        }
        return spans
    }

    private static func matches(_ regex: NSRegularExpression?, in source: NSString, range: NSRange)
        -> [NSTextCheckingResult] {
        regex?.matches(in: source as String, range: range) ?? []
    }

    /// The text, plus the markup on both sides as `.syntax`.
    private static func wrapped(_ range: NSRange, markup: Int, style: MarkdownEditorAnalysis.InlineStyle) -> [Span] {
        guard range.length > markup * 2 else { return [] }
        return [
            Span(range: NSRange(location: range.location, length: markup), style: .syntax),
            Span(range: NSRange(location: range.location + markup, length: range.length - markup * 2), style: style),
            Span(range: NSRange(location: NSMaxRange(range) - markup, length: markup), style: .syntax),
        ]
    }

    private static func linkSpans(_ match: NSTextCheckingResult) -> [Span] {
        let text = match.range(at: 1)
        let address = match.range(at: 2)
        return [
            Span(range: NSRange(location: match.range.location, length: 1), style: .syntax),
            Span(range: text, style: .linkText),
            Span(range: NSRange(location: NSMaxRange(text), length: 2), style: .syntax),
            Span(range: address, style: .linkAddress),
            Span(range: NSRange(location: NSMaxRange(address), length: 1), style: .syntax),
        ]
    }
}
