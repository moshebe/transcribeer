import Foundation
import TranscribeerSessions

/// Pages through a transcript so a long meeting doesn't fill the model's
/// context in one call.
enum TranscriptPage {
    /// One line per turn, `[MM:SS] Speaker: text`, with Whisper tokens and
    /// hard wraps removed. Text that isn't in the transcript format is
    /// cleaned and kept as it is.
    static func clean(_ raw: String) -> String {
        let lines = TranscriptParser.parse(raw)
        guard !lines.isEmpty else { return TranscriptParser.sanitize(raw) }
        return lines
            .map { "[\(TranscriptParser.formatTimestamp($0.start))] \($0.speaker): \($0.text)" }
            .joined(separator: "\n")
    }

    /// Characters `offset..<offset + maxChars` of `text`. When the page
    /// doesn't reach the end, it ends after the last full line, if that line
    /// ends in the second half of the page.
    static func make(text: String, offset: Int, maxChars: Int) throws -> JSONRPC.Object {
        let characters = Array(text)
        guard offset <= characters.count else {
            throw ToolInputError(
                "transcript_offset \(offset) is past the end of the transcript (\(characters.count) characters).",
            )
        }
        var end = min(offset + maxChars, characters.count)
        if end < characters.count,
           let newline = characters[offset..<end].lastIndex(of: "\n"),
           newline >= offset + maxChars / 2 {
            end = newline + 1
        }
        return [
            "text": String(characters[offset..<end]),
            "offset": offset,
            "returned_chars": end - offset,
            "total_chars": characters.count,
            "next_offset": end < characters.count ? end : NSNull(),
        ]
    }
}
