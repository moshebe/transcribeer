import AVFoundation
import Foundation

/// Canonical filenames for per-source recordings.
///
/// Capture writes raw CAF files first because they are cheap append targets.
/// Session finalization may replace them with compressed M4A sidecars for
/// long-term storage; transcription should accept either shape.
public enum SourceAudioFiles {
    public enum Source: String, CaseIterable, Sendable {
        case mic
        case sys
    }

    public static func rawURL(in session: URL, source: Source) -> URL {
        session.appendingPathComponent("audio.\(source.rawValue).caf")
    }

    public static func compressedURL(in session: URL, source: Source) -> URL {
        session.appendingPathComponent("audio.\(source.rawValue).m4a")
    }

    /// The recording of `source` to transcribe, or `nil` when there is none
    /// or when the recordings belong to a longer meeting
    /// (`outliveMixedAudio`): then `audio.m4a` is used.
    public static func preferredURL(in session: URL, source: Source) -> URL? {
        guard !outliveMixedAudio(in: session) else { return nil }
        let raw = rawURL(in: session, source: source)
        if isNonEmpty(raw) { return raw }

        let compressed = compressedURL(in: session, source: source)
        return isNonEmpty(compressed) ? compressed : nil
    }

    public static func isNonEmpty(_ url: URL) -> Bool {
        byteCount(url) > 0
    }

    /// Size of the file at `url` in bytes, or 0 if it can't be read.
    public static func byteCount(_ url: URL) -> UInt64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return 0
        }

        return switch attributes[.size] {
        case let size as UInt64: size
        case let size as NSNumber: size.uint64Value
        default: 0
        }
    }

    /// Length of the audio file at `url` in seconds, read with `AVAudioFile`,
    /// or nil when it can't be opened. A CAF cut off by a crash reads to the
    /// end of its data.
    public static func durationSeconds(_ url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let sampleRate = file.fileFormat.sampleRate
        return sampleRate > 0 ? Double(file.length) / sampleRate : nil
    }

    // MARK: - Split by an older version

    /// How much longer than `audio.m4a` a recording may be. A real recording
    /// is at most a few AAC packets longer.
    public static let mixedAudioTolerance = 0.5

    /// True when a microphone or system recording is longer than the mixed
    /// audio of the session. A split by an older version cut only
    /// `audio.m4a`: the first half kept the recordings of the whole meeting
    /// and no `timing.json`. Those recordings must not be transcribed, or the
    /// cut part comes back. They are not deleted: they are the user's audio.
    ///
    /// A session with `timing.json` is never such a session, so this reads no
    /// audio for it.
    public static func outliveMixedAudio(in session: URL) -> Bool {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: session.appendingPathComponent("timing.json").path) else {
            return false
        }
        let mixed = ["audio.m4a", "audio.wav"]
            .map { session.appendingPathComponent($0) }
            .first { fileManager.fileExists(atPath: $0.path) }
        guard let mixed, let mixedSeconds = durationSeconds(mixed) else { return false }
        return Source.allCases.contains { source in
            [rawURL(in: session, source: source), compressedURL(in: session, source: source)].contains { url in
                guard isNonEmpty(url), let seconds = durationSeconds(url) else { return false }
                return seconds > mixedSeconds + mixedAudioTolerance
            }
        }
    }
}
