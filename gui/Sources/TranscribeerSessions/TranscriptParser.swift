import Foundation

/// A parsed transcript line: one speaker, a [start, end] window, cleaned text.
/// Used by the transcript viewer to render clickable timestamps.
public struct TranscriptLine: Identifiable, Hashable, Sendable {
    public let id: Int
    public let start: Double
    public let end: Double
    public let speaker: String
    public let text: String

    public init(id: Int, start: Double, end: Double, speaker: String, text: String) {
        self.id = id
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
    }
}

/// Reads the `transcript.txt` format back into lines.
///
/// The writer (`TranscriptFormatter.formatDual` in TranscribeerCore) lives
/// with the transcription code. The reader lives here, so tools that only
/// read sessions (the MCP server) do not link the transcription stack.
public enum TranscriptParser {
    /// Longest text a parsed transcript line may hold before `parse` splits it.
    /// Guards transcripts written before `TranscriptFormatter.maxMergedDuration` existed.
    public static let maxLineCharacters = 1_000

    /// Formats seconds as MM:SS. A time that isn't a valid span (see
    /// `SessionFiles.validSeconds`) shows as 00:00 instead of trapping.
    public static func formatTimestamp(_ seconds: Double) -> String {
        let total = Int(SessionFiles.validSeconds(seconds) ?? 0)
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    /// Strip Whisper special tokens (e.g. `<|startoftranscript|>`, `<|he|>`,
    /// `<|0.00|>`, `<|endoftext|>`) and collapse whitespace.
    ///
    /// New transcripts pass `skipSpecialTokens: true` so WhisperKit never emits
    /// these tokens in the first place. This stays as a defense-in-depth /
    /// migration step for older `transcript.txt` files written before that fix.
    public static func sanitize(_ text: String) -> String {
        var cleaned = text.replacingOccurrences(
            of: #"<\|[^|]*\|>"#,
            with: " ",
            options: .regularExpression,
        )
        cleaned = cleaned.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression,
        )
        return cleaned.trimmingCharacters(in: .whitespaces)
    }

    /// Parse a formatted transcript string back into structured lines.
    ///
    /// Accepts the `[MM:SS -> MM:SS] Speaker: text` shape produced by
    /// `formatDual(_:)`. Lines that don't match the header pattern are folded
    /// into the previous line's text (so hard-wrapped paragraphs stay intact).
    /// Supports `HH:MM:SS` timestamps too, for long recordings.
    public static func parse(_ transcript: String) -> [TranscriptLine] {
        guard !transcript.isEmpty else { return [] }

        // Leading component is unbounded: `formatTimestamp` writes minutes past 99
        // for recordings of 100+ minutes.
        let pattern = #"^\[(\d+(?::\d{2}){1,2}) -> (\d+(?::\d{2}){1,2})\]\s+([^:]+?):\s*(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var lines: [TranscriptLine] = []
        var nextID = 0
        for raw in transcript.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range), match.numberOfRanges == 5,
               let startRange = Range(match.range(at: 1), in: trimmed),
               let endRange = Range(match.range(at: 2), in: trimmed),
               let speakerRange = Range(match.range(at: 3), in: trimmed),
               let textRange = Range(match.range(at: 4), in: trimmed) {
                lines.append(TranscriptLine(
                    id: nextID,
                    start: parseTimestamp(String(trimmed[startRange])),
                    end: parseTimestamp(String(trimmed[endRange])),
                    speaker: String(trimmed[speakerRange]).trimmingCharacters(in: .whitespaces),
                    text: sanitize(String(trimmed[textRange])),
                ))
                nextID += 1
            } else if var last = lines.popLast() {
                let cleaned = sanitize(trimmed)
                last = TranscriptLine(
                    id: last.id,
                    start: last.start,
                    end: last.end,
                    speaker: last.speaker,
                    text: last.text.isEmpty ? cleaned : last.text + " " + cleaned,
                )
                lines.append(last)
            }
        }
        return lines
            .flatMap(splitOversized)
            .enumerated()
            .map { index, line in
                TranscriptLine(id: index, start: line.start, end: line.end, speaker: line.speaker, text: line.text)
            }
    }

    /// Splits a line longer than `maxLineCharacters` into word-boundary chunks,
    /// preferring sentence ends. Timestamps are interpolated by character
    /// offset — approximate, but keeps click-to-seek roughly on target.
    public static func splitOversized(_ line: TranscriptLine) -> [TranscriptLine] {
        guard line.text.count > maxLineCharacters else { return [line] }
        var chunks: [String] = []
        var current = ""
        for word in line.text.split(separator: " ") {
            if !current.isEmpty, current.count + word.count + 1 > maxLineCharacters {
                chunks.append(current)
                current = ""
            }
            current += current.isEmpty ? String(word) : " " + word
            if current.count >= maxLineCharacters / 2, let end = word.last, ".?!".contains(end) {
                chunks.append(current)
                current = ""
            }
        }
        if !current.isEmpty { chunks.append(current) }

        let total = Double(line.text.count)
        let span = line.end - line.start
        var consumed = 0
        return chunks.map { chunk in
            let start = line.start + span * Double(consumed) / total
            consumed += chunk.count + 1
            let end = min(line.end, line.start + span * Double(consumed) / total)
            return TranscriptLine(id: line.id, start: start, end: end, speaker: line.speaker, text: chunk)
        }
    }

    /// Parse `MM:SS` or `HH:MM:SS` into seconds. Returns 0 on malformed input.
    /// The sum is in `Double`, so a damaged file with a huge number can't
    /// overflow `Int`; a time above `SessionFiles.maxSeconds` reads as 0.
    private static func parseTimestamp(_ string: String) -> Double {
        let parts = string.split(separator: ":").compactMap { Double($0) }
        let seconds: Double = switch parts.count {
        case 2: parts[0] * 60 + parts[1]
        case 3: parts[0] * 3_600 + parts[1] * 60 + parts[2]
        default: 0
        }
        return SessionFiles.validSeconds(seconds) ?? 0
    }
}
