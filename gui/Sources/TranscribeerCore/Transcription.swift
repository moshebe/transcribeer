import Foundation

/// A single transcribed segment with timing info.
public struct TranscriptSegment: Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    /// The decoder's text compression ratio for this segment's window. A high
    /// value means repetitive text. WhisperKit and OpenAI `whisper-1` report it;
    /// other backends leave it `nil`. `HallucinationFilter` uses it as loop evidence.
    public let compressionRatio: Double?

    public init(start: Double, end: Double, text: String, compressionRatio: Double? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.compressionRatio = compressionRatio
    }
}
