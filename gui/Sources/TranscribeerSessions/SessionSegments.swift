import Foundation

/// `segments.json`: the segments a transcriber returned, before the speakers
/// were labelled and the lines joined.
///
/// Written next to `transcript.txt` by every backend since format version 1.
/// "Fix Speakers" labels these again with the current rules, at no cost. Times
/// are on the session timeline, as in `transcript.txt`, but not rounded.
///
/// The file holds the words of the meeting: never log its text. A reader that
/// does not know the file ignores it. A file with a newer `version` than
/// `currentVersion`, or one that does not decode, reads as `nil`.
public struct SessionSegments: Codable, Equatable, Sendable {
    public static let fileName = "segments.json"
    public static let currentVersion = 1

    /// The audio a segment came from.
    public enum Source: String, Codable, Sendable {
        /// The microphone (`audio.mic.*`).
        case mic
        /// The system audio (`audio.sys.*`): the other people in a call.
        case sys
        /// One mixed file (`audio.m4a`) of a session without source files.
        case mixed
    }

    public struct Segment: Codable, Equatable, Sendable {
        public var source: Source
        /// Seconds on the session timeline.
        public var start: Double
        public var end: Double
        public var text: String

        public init(source: Source, start: Double, end: Double, text: String) {
            self.source = source
            self.start = start
            self.end = end
            self.text = text
        }
    }

    public var version: Int
    public var segments: [Segment]

    public init(segments: [Segment], version: Int = Self.currentVersion) {
        self.version = version
        self.segments = segments
    }

    // MARK: - Read and write

    /// The file of `dir`, or `nil` when it is missing, damaged or newer.
    public static func read(_ dir: URL) -> Self? {
        let url = dir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    /// `nil` when `data` is not a file of a version this reader knows, or
    /// holds a time that is not a valid span.
    public static func decode(_ data: Data) -> Self? {
        guard let file = try? JSONDecoder().decode(Self.self, from: data),
              (1...currentVersion).contains(file.version),
              file.segments.allSatisfy({ SessionFiles.validSeconds($0.start) != nil && $0.end.isFinite })
        else { return nil }
        return file
    }

    /// The JSON text of the file.
    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    // MARK: - Split

    /// The two halves of a split at `time`: segments that start before it
    /// stay on the left, clamped to `time`; the rest move to the right and
    /// start from zero. Same rule as the split of `transcript.txt`.
    public func partition(at time: Double) -> (left: Self?, right: Self?) {
        var left: [Segment] = []
        var right: [Segment] = []
        for seg in segments {
            if seg.start < time {
                left.append(Segment(source: seg.source, start: seg.start, end: min(seg.end, time), text: seg.text))
            } else {
                right.append(Segment(
                    source: seg.source,
                    start: seg.start - time,
                    end: max(0, seg.end - time),
                    text: seg.text,
                ))
            }
        }
        return (
            left.isEmpty ? nil : Self(segments: left, version: version),
            right.isEmpty ? nil : Self(segments: right, version: version),
        )
    }
}
