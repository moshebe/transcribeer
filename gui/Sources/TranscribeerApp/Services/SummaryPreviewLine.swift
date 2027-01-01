import Foundation

/// The first useful line of a Markdown summary, as plain text for the
/// sidebar: "## Summary" and "- **API:** ready" become "API: ready".
enum SummaryPreviewLine {
    static func make(from markdown: String) -> String? {
        let lines = markdown.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in line.contains { $0.isLetter || $0.isNumber } }
        // A heading such as "Summary" says nothing. Use it only when the
        // summary has nothing else.
        let content = lines.first { !$0.hasPrefix("#") && !$0.hasPrefix("|") } ?? lines.first
        return content.map(plain).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `line` without list marks, heading marks, emphasis, code marks and link addresses.
    static func plain(_ line: String) -> String {
        let steps = [
            (#"^(?:>\s*|#{1,6}\s+|[-*+]\s+|\d{1,9}[.)]\s+|\[[ xX]\]\s+)+"#, ""),
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"\*\*|__|~~|`"#, ""),
            (#"(?<![\w*])\*(\S(?:[^*]*\S)?)\*(?![\w*])"#, "$1"),
        ]
        return steps.reduce(line) { text, step in
            text.replacingOccurrences(of: step.0, with: step.1, options: .regularExpression)
        }
        .trimmingCharacters(in: .whitespaces)
    }
}
