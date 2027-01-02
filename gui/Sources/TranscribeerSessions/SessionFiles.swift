import AVFoundation
import Foundation

/// Read helpers for one session folder: `meta.json`, dates, audio.
///
/// The app (`SessionManager`) and the MCP server share these, so both read
/// the same fields the same way. Writers stay in the app.
public enum SessionFiles {
    public static let metaFile = "meta.json"
    public static let transcriptFile = "transcript.txt"
    public static let summaryFile = "summary.md"
    public static let descriptionFile = "description.txt"
    public static let audioFiles = ["audio.m4a", "audio.wav"]

    /// `meta.json` as a dictionary. Empty when the file is missing or not a
    /// JSON object, so a damaged file never hides the session.
    public static func readMeta(_ dir: URL) -> [String: Any] {
        let path = dir.appendingPathComponent(metaFile)
        guard let data = try? Data(contentsOf: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return json
    }

    /// ISO-8601 with fractional seconds. Every date in `meta.json` is written
    /// with this formatter.
    public static let isoFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt
    }()

    private static let isoFormatterNoFraction: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt
    }()

    /// Accept ISO-8601 strings either with or without fractional seconds so
    /// manually-edited meta.json entries still parse.
    public static func parseDate(_ raw: Any?) -> Date? {
        guard let string = raw as? String, !string.isEmpty else { return nil }
        return isoFormatter.date(from: string) ?? isoFormatterNoFraction.date(from: string)
    }

    /// Meeting participants stored in `meta.json`, in first-seen order. Older
    /// versions stored headings of the Zoom list and unread role texts as
    /// names: `ZoomLabel` repairs them here.
    public static func participants(from meta: [String: Any]) -> [SessionParticipant] {
        guard let array = meta["participants"] as? [[String: Any]] else { return [] }
        var byName: [String: Int] = [:]
        var result: [SessionParticipant] = []
        for participant in array.compactMap(SessionParticipant.init(dict:)).compactMap(\.repaired) {
            if let index = byName[participant.name] {
                result[index] = result[index].merged(with: participant)
            } else {
                byName[participant.name] = result.count
                result.append(participant)
            }
        }
        return result
    }

    /// People of a session: participants seen in the call (the user not
    /// counted), then the invited people with the user's edits (name, else
    /// email). Each name once, case ignored.
    public static func people(from meta: [String: Any], book: PeopleBook? = nil) -> [String] {
        let seen = participants(from: meta).filter { !$0.isMe }.map { $0.named(by: book).name }
        let invited = SessionPeople.people(in: meta, book: book)
            .compactMap { nonBlank($0.name) ?? $0.email.flatMap(nonBlank) }
        var keys: Set<String> = []
        return (seen + invited).compactMap(nonBlank).filter { keys.insert($0.lowercased()).inserted }
    }

    private static func nonBlank(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func creationDate(of dir: URL) -> Date {
        (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
    }

    /// Locate the audio file in a session directory (M4A preferred, WAV fallback).
    public static func audioURL(in dir: URL) -> URL? {
        audioFiles
            .lazy
            .map(dir.appendingPathComponent)
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Longest time span a session can hold, in seconds (about 115 days).
    /// Times read from disk above it are treated as damaged.
    public static let maxSeconds: Double = 10_000_000

    /// `seconds` when it is a usable time span read from disk: finite, not
    /// negative, at most `maxSeconds`. Converting it to `Int` can't trap.
    public static func validSeconds(_ seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds <= maxSeconds else { return nil }
        return seconds
    }

    /// Audio length in seconds. `nil` when there is no readable audio file.
    public static func audioDurationSeconds(in dir: URL) -> Double? {
        audioURL(in: dir).flatMap(audioDurationSeconds(of:))
    }

    /// Length of the audio file at `url` in seconds, or `nil`.
    public static func audioDurationSeconds(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let sampleRate = file.fileFormat.sampleRate
        guard sampleRate > 0 else { return nil }
        return validSeconds(Double(file.length) / sampleRate)
    }
}
