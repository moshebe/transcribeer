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

    /// The lines that overlap `from...to` (seconds from the recording start),
    /// in the format of `clean`. A line is in the range when it starts at or
    /// before `to` and either starts at or after `from` or ends after it. A
    /// line that ends exactly at `from` is left out.
    ///
    /// The text stops after the last full line that fits in `maxChars` (at
    /// least one line). When lines are left, `next_from_seconds` is the start
    /// of the first one, in whole seconds and always after `from`: pass it as
    /// `transcript_from` to read on. A line that overlaps the cut can come
    /// again on the next page.
    static func range(lines: [TranscriptLine], from: Double, to: Double?, maxChars: Int) -> JSONRPC.Object {
        let inRange = lines.filter { line in
            (to.map { line.start <= $0 } ?? true) && (line.start >= from || line.end > from)
        }
        var rows: [String] = []
        var count = 0
        for line in inRange {
            let row = "[\(TranscriptParser.formatTimestamp(line.start))] \(line.speaker): \(line.text)"
            let added = (rows.isEmpty ? 0 : 1) + row.count
            guard rows.isEmpty || count + added <= maxChars else { break }
            rows.append(row)
            count += added
        }
        let returned = rows.count
        // Rounded down, so the next page can't start after the line. It is
        // always later than `from`, so paging can't repeat one page forever.
        let next = returned < inRange.count
            ? max(Int(inRange[returned].start.rounded(.down)), Int(from.rounded(.down)) + 1)
            : nil
        return [
            "text": rows.joined(separator: "\n"),
            "from_seconds": MeetingTools.wholeSeconds(from) ?? 0,
            "to_seconds": to.flatMap(MeetingTools.wholeSeconds) ?? NSNull(),
            "returned_lines": returned,
            "total_lines": inRange.count,
            "next_from_seconds": next ?? NSNull(),
        ]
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
