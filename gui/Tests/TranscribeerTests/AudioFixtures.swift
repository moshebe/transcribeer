import AVFoundation
import Foundation
import Testing

/// Real audio files and file dates for tests that read lengths with
/// `AVAudioFile`.
enum AudioFixtures {
    /// Write `seconds` of a quiet tone to `url`: PCM for `.caf`, AAC for
    /// `.m4a`. Returns the frames written.
    @discardableResult
    static func writeTone(to url: URL, seconds: Double, sampleRate: Double = 48_000) throws -> Int64 {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false,
        ))
        let settings: [String: Any] = url.pathExtension == "m4a"
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false,
        )
        let chunk = AVAudioFrameCount(sampleRate / 10)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk))
        buffer.frameLength = chunk
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(chunk) {
            samples[index] = sin(Float(index) * 0.05) * 0.3
        }
        let total = Int64(seconds * sampleRate)
        var written: Int64 = 0
        while written < total {
            buffer.frameLength = AVAudioFrameCount(min(Int64(chunk), total - written))
            try file.write(from: buffer)
            written += Int64(buffer.frameLength)
        }
        return written
    }

    /// Set the modification date of every file in `dir` (or of `dir` itself
    /// when it is a file) to `date`.
    static func setModified(_ url: URL, to date: Date) throws {
        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        let targets = isDir.boolValue
            ? try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            : [url]
        for target in targets {
            try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        }
    }

    static func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }
}
