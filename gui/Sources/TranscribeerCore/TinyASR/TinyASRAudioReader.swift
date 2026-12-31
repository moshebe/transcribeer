import AVFoundation

/// Streams an audio file as 16 kHz mono float samples, the input tinyasr takes.
///
/// Reads a bounded block at a time, so an hour-long recording never sits in
/// memory as one array.
final class TinyASRAudioReader {
    static let sampleRate = 16_000.0

    /// Length of the file in seconds.
    let duration: Double

    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private var reachedEnd = false

    init(url: URL) throws {
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw TinyASRError.audioUnreadable(file: url.lastPathComponent, detail: error.localizedDescription)
        }
        let sourceFormat = file.processingFormat
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Self.sampleRate,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: sourceFormat, to: format)
        else {
            throw TinyASRError.audioUnreadable(file: url.lastPathComponent, detail: "unsupported audio format")
        }
        outputFormat = format
        self.converter = converter
        duration = sourceFormat.sampleRate > 0 ? Double(file.length) / sourceFormat.sampleRate : 0
    }

    /// The next block of at most `seconds` of audio, or `nil` at the end of the file.
    func read(seconds: Double) throws -> [Float]? {
        guard !reachedEnd else { return nil }
        let capacity = AVAudioFrameCount(max(1, seconds * Self.sampleRate))
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw TinyASRError.audioUnreadable(file: file.url.lastPathComponent, detail: "out of memory")
        }

        var readError: Error?
        var convertError: NSError?
        let status = converter.convert(to: output, error: &convertError) { [file] _, inputStatus in
            guard
                file.framePosition < file.length,
                let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768)
            else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            do {
                try file.read(into: input)
            } catch {
                readError = error
                inputStatus.pointee = .endOfStream
                return nil
            }
            guard input.frameLength > 0 else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            inputStatus.pointee = .haveData
            return input
        }

        if let failure = readError ?? convertError, status == .error || readError != nil {
            throw TinyASRError.audioUnreadable(
                file: file.url.lastPathComponent,
                detail: failure.localizedDescription
            )
        }
        if status == .endOfStream { reachedEnd = true }

        let count = Int(output.frameLength)
        guard count > 0, let channel = output.floatChannelData?[0] else {
            reachedEnd = true
            return nil
        }
        return Array(UnsafeBufferPointer(start: channel, count: count))
    }
}
