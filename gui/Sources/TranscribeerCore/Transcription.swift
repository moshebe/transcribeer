import Foundation

/// A single transcribed segment with timing info.
public struct TranscriptSegment: Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    /// The backend's probability that the decoding window held no speech.
    /// WhisperKit and OpenAI `whisper-1` report it; other backends leave it `nil`.
    /// `HallucinationFilter` uses it as evidence for known silence phrases.
    public let noSpeechProb: Double?

    public init(start: Double, end: Double, text: String, noSpeechProb: Double? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.noSpeechProb = noSpeechProb
    }
}
