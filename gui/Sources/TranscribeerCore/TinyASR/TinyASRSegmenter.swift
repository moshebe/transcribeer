import Foundation

/// One recognized word with its time in the audio file, in seconds.
public struct TinyASRWord: Sendable, Equatable, Decodable {
    public let text: String
    public let start: Double
    public let end: Double
    /// `true` when the word is written without a space before it
    /// (Chinese and Japanese text, or a line break).
    public let join: Bool

    public init(text: String, start: Double, end: Double, join: Bool = false) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }

    private enum CodingKeys: String, CodingKey {
        case text, start, end, join
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        join = try container.decodeIfPresent(Bool.self, forKey: .join) ?? false
    }
}

/// Groups tinyasr words into transcript segments.
///
/// tinyasr returns words. The transcript format works with segments (one line
/// each), so a segment ends at the end of a sentence, at a long pause, or when
/// it becomes too long.
public enum TinyASRSegmenter {
    /// A silence longer than this between two words starts a new segment.
    static let maxPauseSeconds = 1.5
    /// A segment without sentence punctuation is cut at this length.
    static let maxSegmentSeconds = 30.0
    private static let sentenceEnds: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]

    public static func segments(from words: [TinyASRWord]) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        var current: [TinyASRWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = joined(current)
            current.removeAll(keepingCapacity: true)
            guard !text.isEmpty else { return }
            result.append(TranscriptSegment(start: first.start, end: max(last.end, first.start), text: text))
        }

        for word in words {
            if let first = current.first, let last = current.last {
                let pause = word.start - last.end
                let tooLong = word.end - first.start > maxSegmentSeconds
                if pause > maxPauseSeconds || tooLong || endsSentence(last) {
                    flush()
                }
            }
            current.append(word)
        }
        flush()
        return result
    }

    private static func endsSentence(_ word: TinyASRWord) -> Bool {
        let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Closing quotes and brackets can follow the punctuation mark.
        let core = trimmed.reversed().drop { "\"'”’)»]".contains($0) }
        guard let last = core.first else { return false }
        return sentenceEnds.contains(last)
    }

    private static func joined(_ words: [TinyASRWord]) -> String {
        var text = ""
        for word in words {
            let piece = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if !text.isEmpty && !word.join { text += " " }
            text += piece
        }
        return text
    }
}
