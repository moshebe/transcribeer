import Foundation
import TranscribeerSessions

/// A segment with speaker assignment.
public struct LabeledSegment: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let speaker: String
    public let text: String
    /// The audio the segment came from. `nil` for a line read back from
    /// `transcript.txt`, which does not record it.
    public let source: SessionSegments.Source?

    public init(start: Double, end: Double, speaker: String, text: String, source: SessionSegments.Source? = nil) {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.source = source
    }

    /// The same segment with another speaker label.
    public func labelled(_ speaker: String) -> Self {
        Self(start: start, end: end, speaker: speaker, text: text, source: source)
    }
}

/// Merges Whisper segments with diarization and formats the transcript.
public enum TranscriptFormatter {
    /// Assign a speaker label to each Whisper segment based on overlap
    /// with diarization segments.
    ///
    /// Matching priority:
    /// 1. Maximum temporal overlap — the diar segment that shares the most
    ///    time with the whisper segment wins.
    /// 2. Nearest segment — when no diar segment overlaps at all, pick the
    ///    one with the smallest temporal distance to the whisper midpoint.
    ///    This handles tail segments that extend past the last diarized
    ///    interval (pyannote often truncates the tail), ensuring they snap
    ///    to the last real speaker rather than defaulting to UNKNOWN or
    ///    being stolen by an earlier long segment via midpoint containment.
    ///
    /// Falls back to "UNKNOWN" only when `diarSegments` is empty.
    public static func assignSpeakers(
        whisperSegments: [TranscriptSegment],
        diarSegments: [DiarSegment],
        source: SessionSegments.Source? = nil
    ) -> [LabeledSegment] {
        // Sort once for deterministic distance tie-breaking (nearest end/start).
        let sorted = diarSegments.sorted { $0.start < $1.start }

        return whisperSegments.map { ws in
            guard !sorted.isEmpty else {
                return LabeledSegment(start: ws.start, end: ws.end, speaker: "UNKNOWN", text: ws.text, source: source)
            }

            let wsMid = (ws.start + ws.end) / 2

            // Primary pass: find best overlap.
            var bestOverlap = 0.0
            var bestSpeaker = ""
            for ds in sorted {
                let overlap = max(0, min(ws.end, ds.end) - max(ws.start, ds.start))
                if overlap > bestOverlap {
                    bestOverlap = overlap
                    bestSpeaker = ds.speaker
                }
            }

            if bestOverlap > 0 {
                return LabeledSegment(start: ws.start, end: ws.end, speaker: bestSpeaker, text: ws.text, source: source)
            }

            // Fallback: nearest diar segment by distance from whisper midpoint.
            // Distance is 0 when midpoint is inside the diar segment (containment),
            // otherwise the gap from the midpoint to the nearest edge.
            let speaker = sorted.min(by: { distanceToMid($0, mid: wsMid) < distanceToMid($1, mid: wsMid) })?.speaker
                ?? "UNKNOWN"
            return LabeledSegment(start: ws.start, end: ws.end, speaker: speaker, text: ws.text, source: source)
        }
    }

    /// Temporal distance from `mid` to the diar segment.
    /// Returns 0 when `mid` is inside the segment, otherwise the gap length.
    private static func distanceToMid(_ ds: DiarSegment, mid: Double) -> Double {
        if ds.start <= mid && mid <= ds.end { return 0 }
        return mid < ds.start ? ds.start - mid : mid - ds.end
    }

    /// Format labeled segments for dual-source output: use speaker labels
    /// directly (no renumbering), merge consecutive same-speaker lines.
    public static func formatDual(_ segments: [LabeledSegment]) -> String {
        guard !segments.isEmpty else { return "" }
        return render(mergeConsecutive(segments))
    }

    /// Longest span (seconds) a merged same-speaker line may cover. Without a
    /// cap, a single-speaker recording (mic only) collapses into one line for
    /// the whole session — useless for seeking and large enough to crash
    /// AppKit's text field editor when the user clicks it.
    static let maxMergedDuration: Double = 60

    /// Longest text a parsed transcript line may hold before `parse` splits it.
    static let maxLineCharacters = TranscriptParser.maxLineCharacters

    /// Merge consecutive segments with the same speaker; `end` and `text` are
    /// accumulated, `start` and `speaker` come from the first segment in the run.
    /// A run is closed once it would exceed `maxMergedDuration`.
    private static func mergeConsecutive(_ segments: [LabeledSegment]) -> [LabeledSegment] {
        var merged: [LabeledSegment] = []
        for seg in segments {
            if let last = merged.last, last.speaker == seg.speaker,
               seg.end - last.start <= maxMergedDuration {
                let prev = merged.removeLast()
                merged.append(LabeledSegment(
                    start: prev.start,
                    end: seg.end,
                    speaker: prev.speaker,
                    text: prev.text + " " + seg.text,
                    source: prev.source == seg.source ? prev.source : nil
                ))
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    private static func render(_ segments: [LabeledSegment]) -> String {
        segments.map { seg in
            "[\(formatTimestamp(seg.start)) -> \(formatTimestamp(seg.end))] \(seg.speaker): \(sanitize(seg.text))"
        }.joined(separator: "\n")
    }

    /// Formats seconds as MM:SS. See `TranscriptParser.formatTimestamp(_:)`.
    public static func formatTimestamp(_ seconds: Double) -> String {
        TranscriptParser.formatTimestamp(seconds)
    }

    /// Strip Whisper special tokens. See `TranscriptParser.sanitize(_:)`.
    public static func sanitize(_ text: String) -> String {
        TranscriptParser.sanitize(text)
    }

    /// The `segments.json` content for `segments`: source, times and clean
    /// text of each one. `nil` when a segment has no source.
    public static func sourceSegments(_ segments: [LabeledSegment]) -> SessionSegments? {
        var out: [SessionSegments.Segment] = []
        out.reserveCapacity(segments.count)
        for seg in segments {
            guard let source = seg.source else { return nil }
            out.append(.init(source: source, start: seg.start, end: seg.end, text: sanitize(seg.text)))
        }
        return SessionSegments(segments: out)
    }

    /// Parse a formatted transcript. See `TranscriptParser.parse(_:)`.
    public static func parse(_ transcript: String) -> [TranscriptLine] {
        TranscriptParser.parse(transcript)
    }
}
