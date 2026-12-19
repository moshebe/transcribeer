import AVFoundation
import Foundation
import Testing
@testable import TranscribeerCore

/// The dual-source path with a mocked Whisper backend: speech, a long run of
/// digital silence, speech. The mock returns what Whisper does on such a file
/// (a loop and stock phrases inside the gap); the filter must remove them and
/// keep the speech on both sides.
struct HallucinationFilterPipelineTests {
    private static let sampleRate = 16_000.0

    /// Mono 16 kHz WAV: `speech` s of a 440 Hz tone, `gap` s of zeros, `speech` s of tone.
    private static func writeSpeechGapSpeech(to url: URL, speech: Double, gap: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for (seconds, isTone) in [(speech, true), (gap, false), (speech, true)] {
            let frames = AVAudioFrameCount(seconds * sampleRate)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let samples = try #require(buffer.floatChannelData?[0])
            for idx in 0..<Int(frames) {
                samples[idx] = isTone ? 0.3 * sin(2 * .pi * 440 * Float(idx) / Float(sampleRate)) : 0
            }
            try file.write(from: buffer)
        }
    }

    /// What Whisper returns for that file: real speech at both ends, and
    /// inside the silent gap a sentence loop plus stock silence phrases.
    private static func whisperOutputWithGapHallucinations(gapStart: Double, gapEnd: Double) -> [TranscriptSegment] {
        var segments = [TranscriptSegment(start: 0, end: 4.8, text: "Let's start with the budget review.")]
        var time = gapStart
        while time + 3 <= gapEnd - 30 {
            segments.append(TranscriptSegment(
                start: time, end: time + 3, text: "Thank you for your time today."
            ))
            time += 3
        }
        // WhisperKit 0.18 reports no no-speech score, and one copy per window
        // has a normal compression ratio, so only the audio shows these are not speech.
        segments.append(TranscriptSegment(start: gapEnd - 28, end: gapEnd - 26, text: "Thank you."))
        segments.append(TranscriptSegment(
            start: gapEnd - 20, end: gapEnd - 18, text: "Subtitles by the Amara.org community"
        ))
        segments.append(TranscriptSegment(start: gapEnd + 0.2, end: gapEnd + 4.5, text: "Okay, back to the numbers."))
        return segments
    }

    @Test("A long digital-silence gap between two speech parts keeps only the speech")
    func silenceGapBetweenSpeech() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hallucination-gap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let micURL = dir.appendingPathComponent("audio.mic.wav")
        let sysURL = dir.appendingPathComponent("audio.sys.wav")
        try Self.writeSpeechGapSpeech(to: micURL, speech: 5, gap: 120)
        try Self.writeSpeechGapSpeech(to: sysURL, speech: 5, gap: 120)

        try await dualSourceTranscriberMockLock.withLock {
            let originalTranscribe = DualSourceTranscriber.transcribeChunkFunc
            defer { DualSourceTranscriber.transcribeChunkFunc = originalTranscribe }

            DualSourceTranscriber.transcribeChunkFunc = { url, _, _, _, _, _, _ in
                if url == micURL {
                    return ChunkedTranscriber.TranscriptionOutput(
                        segments: Self.whisperOutputWithGapHallucinations(gapStart: 5, gapEnd: 125),
                        detectedLanguage: nil
                    )
                }
                // The other side answers "Yes." three times in a row: real speech.
                return ChunkedTranscriber.TranscriptionOutput(
                    segments: [
                        TranscriptSegment(start: 1, end: 1.5, text: "Yes."),
                        TranscriptSegment(start: 2, end: 2.5, text: "Yes."),
                        TranscriptSegment(start: 3, end: 3.5, text: "Yes."),
                    ] + (0..<4).map { idx in
                        // A real sentence said four times over speech audio: stays.
                        let begin = 125.2 + Double(idx) * 1.1
                        return TranscriptSegment(start: begin, end: begin + 1, text: "Can you hear me now?")
                    },
                    detectedLanguage: nil
                )
            }

            var cfg = AppConfig()
            cfg.audio.selfLabel = "You"
            cfg.audio.otherLabel = "Them"
            cfg.audio.diarizeMicMultiuser = false
            // `ensureAudibleFunc` stays real: the synthetic file must pass it.
            let output = try await DualSourceTranscriber.transcribeDual(
                mic: micURL,
                sys: sysURL,
                timing: .init(micStartEpoch: 0, sysStartEpoch: 0),
                cfg: cfg,
                progress: .init(mic: nil, sys: nil)
            )

            let mine = output.segments.filter { $0.speaker == "You" }.map(\.text)
            #expect(mine == [
                "Let's start with the budget review.",
                "Thank you for your time today.",
                "Okay, back to the numbers.",
            ])
            let theirs = output.segments.filter { $0.speaker == "Them" }.map(\.text)
            #expect(theirs == ["Yes.", "Yes.", "Yes."] + Array(repeating: "Can you hear me now?", count: 4))
        }
    }
}
