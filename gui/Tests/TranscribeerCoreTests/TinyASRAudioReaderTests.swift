import AVFoundation
import Foundation
import Testing
@testable import TranscribeerCore

struct TinyASRAudioReaderTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tinyasr-reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Writes a 48 kHz CAF file. Each channel holds a 440 Hz tone at the given amplitude.
    private func writeTone(name: String, amplitudes: [Float], seconds: Double = 1) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let sampleRate = 48_000.0
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: AVAudioChannelCount(amplitudes.count)
        ))
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channels = try #require(buffer.floatChannelData)
        for (channel, amplitude) in amplitudes.enumerated() {
            for frame in 0..<Int(frames) {
                channels[channel][frame] = amplitude * sin(2 * .pi * 440 * Float(frame) / Float(sampleRate))
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    private func readAll(_ url: URL) throws -> [Float] {
        let reader = try TinyASRAudioReader(url: url)
        var samples: [Float] = []
        while let block = try reader.read(seconds: 0.4) {
            samples += block
        }
        return samples
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    @Test("A mono file comes out as 16 kHz samples of the same length")
    func resamplesMono() throws {
        let samples = try readAll(writeTone(name: "mono.caf", amplitudes: [0.5]))

        #expect(abs(samples.count - 16_000) <= 16)
        #expect(abs(rms(samples) - 0.5 / Float(2).squareRoot()) < 0.02)
    }

    @Test("Speech on the right channel only is kept")
    func keepsRightChannel() throws {
        let samples = try readAll(writeTone(name: "right.caf", amplitudes: [0, 0.5]))

        // The mix is the average of the channels: half the amplitude.
        #expect(abs(rms(samples) - 0.25 / Float(2).squareRoot()) < 0.02)
    }

    @Test("A file that is not audio gives a clear error")
    func rejectsNonAudio() throws {
        let url = folder.appendingPathComponent("text.caf")
        try Data("not audio".utf8).write(to: url)

        #expect(throws: TinyASRError.self) {
            _ = try TinyASRAudioReader(url: url)
        }
    }
}
