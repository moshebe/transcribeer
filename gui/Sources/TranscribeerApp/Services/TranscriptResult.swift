import Foundation
import TranscribeerCore
import TranscribeerSessions

/// What a transcription gives: the `transcript.txt` text and the segments
/// before they were labelled and joined (`segments.json`). Every backend
/// returns one, so every transcript has its segments.
struct TranscriptResult: Sendable {
    let text: String
    /// `nil` only when a segment has no source (never for the current backends).
    let segments: SessionSegments?

    init(text: String, segments: SessionSegments?) {
        self.text = text
        self.segments = segments
    }

    init(_ labeled: [LabeledSegment]) {
        self.init(text: TranscriptFormatter.formatDual(labeled), segments: TranscriptFormatter.sourceSegments(labeled))
    }
}
