import AVFoundation
import Foundation

/// Peak level of an audio file in short frames. `HallucinationFilter` uses it
/// as independent evidence that the audio under a segment is silent.
public struct AudioLevelMap: Sendable {
    /// Length of one frame, in seconds.
    public let frameSeconds: Double
    /// Peak absolute sample value of each frame, all channels.
    public let peaks: [Float]

    /// Frame length used by `load`.
    public static let defaultFrameSeconds = 0.1
    /// A frame is silent when its peak is below this value (about -60 dBFS).
    /// Same value as `AudioValidation.defaultPeakThreshold`: digital silence
    /// and dither pass, a quiet room's mic noise usually does not.
    public static let silencePeak: Float = AudioValidation.defaultPeakThreshold
    /// Seconds ignored at each end of a segment, because Whisper timestamps
    /// can run a little into the speech around a pause.
    public static let edgeMargin = 0.3

    public init(frameSeconds: Double, peaks: [Float]) {
        self.frameSeconds = frameSeconds
        self.peaks = peaks
    }

    /// `true` only when every frame between `start` and `end` (less
    /// `edgeMargin` at each end) is silent. `false` when the span is too short
    /// to check or lies outside the file: no evidence means "not silent".
    public func isSilent(from start: Double, to end: Double) -> Bool {
        let lower = start + Self.edgeMargin
        let upper = end - Self.edgeMargin
        guard frameSeconds > 0, upper > lower, lower >= 0 else { return false }
        let first = Int((lower / frameSeconds).rounded(.down))
        let last = Int((upper / frameSeconds).rounded(.up)) - 1
        guard first <= last, last < peaks.count else { return false }
        return peaks[first...last].allSatisfy { $0 < Self.silencePeak }
    }

    // MARK: - I/O

    /// Read `url` once and measure the peak of each frame.
    public static func load(url: URL, frameSeconds: Double = defaultFrameSeconds) throws -> Self {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frameLength = AVAudioFrameCount(max(1, (frameSeconds * format.sampleRate).rounded()))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength * 100) else {
            return Self(frameSeconds: frameSeconds, peaks: [])
        }
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(Double(file.length) / Double(frameLength)) + 1)
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            let count = Int(buffer.frameLength)
            for frameStart in stride(from: 0, to: count, by: Int(frameLength)) {
                let frameEnd = min(count, frameStart + Int(frameLength))
                var peak: Float = 0
                for channel in 0..<Int(format.channelCount) {
                    for idx in frameStart..<frameEnd {
                        peak = max(peak, abs(channels[channel][idx]))
                    }
                }
                peaks.append(peak)
            }
        }
        return Self(frameSeconds: frameSeconds, peaks: peaks)
    }

    /// A `HallucinationFilter.SilenceCheck` that reads `url` only on its first
    /// call, so a transcript with nothing to check costs no extra I/O. If the
    /// file cannot be read, every check answers "not silent".
    public static func lazySilenceCheck(url: URL?) -> HallucinationFilter.SilenceCheck {
        guard let url else { return { _ in false } }
        var map: Self?
        var loaded = false
        return { seg in
            if !loaded {
                loaded = true
                map = try? load(url: url)
            }
            return map?.isSilent(from: seg.start, to: seg.end) ?? false
        }
    }
}
