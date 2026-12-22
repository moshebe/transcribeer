import Foundation
import TranscribeerSessions

/// A subtitle file format that the session export can write.
enum SubtitleFormat: String, CaseIterable {
    case srt
    case vtt

    /// File name inside the session folder.
    var fileName: String { "transcript.\(rawValue)" }
}

/// Pure formatting of transcript lines into SRT and WebVTT text.
///
/// The input is the parsed `transcript.txt` (`TranscriptParser.parse`), so the
/// subtitles hold the same segments and speaker labels as the transcript.
enum SubtitleFormatter {
    static func format(_ lines: [TranscriptLine], as format: SubtitleFormat) -> String {
        let cues = timedCues(lines)
        switch format {
        case .srt:
            return cues.enumerated().map { index, line in
                let time = "\(timestamp(line.start, separator: ",")) --> \(timestamp(line.end, separator: ","))"
                return "\(index + 1)\n\(time)\n[\(line.speaker)] \(line.text)\n"
            }.joined(separator: "\n")
        case .vtt:
            let body = cues.map { line in
                let time = "\(timestamp(line.start, separator: ".")) --> \(timestamp(line.end, separator: "."))"
                return "\(time)\n<v \(escape(line.speaker))>\(escape(line.text))\n"
            }
            return (["WEBVTT\n"] + body).joined(separator: "\n")
        }
    }

    /// `HH:MM:SS<separator>mmm`. The hour count has no upper limit, so a
    /// recording over 99 minutes keeps counting. A time that is not a valid
    /// span reads as zero.
    static func timestamp(_ seconds: Double, separator: String) -> String {
        let totalMs = Int(((SessionFiles.validSeconds(seconds) ?? 0) * 1_000).rounded())
        let hours = totalMs / 3_600_000
        let minutes = totalMs / 60_000 % 60
        let secs = totalMs / 1_000 % 60
        let millis = totalMs % 1_000
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, secs, separator, millis)
    }

    /// The non-empty lines, each with an end later than its start.
    ///
    /// `transcript.txt` holds whole seconds, so a short line has `end == start`.
    /// WebVTT requires `end > start`. Such a cue ends where the next cue
    /// starts, if that is later, but after `maxFilledDuration` at most, so one
    /// word before a long silence does not stay on screen. With no later cue
    /// it lasts one second.
    static let maxFilledDuration: Double = 3

    static func timedCues(_ lines: [TranscriptLine]) -> [TranscriptLine] {
        let cues = lines.filter { !$0.text.isEmpty }
        return cues.enumerated().map { index, line in
            let start = SessionFiles.validSeconds(line.start) ?? 0
            let end = SessionFiles.validSeconds(line.end) ?? 0
            guard end <= start else { return line }
            let next = cues.dropFirst(index + 1).first.flatMap { SessionFiles.validSeconds($0.start) }
            let fixedEnd = next.flatMap { $0 > start ? min($0, start + maxFilledDuration) : nil } ?? start + 1
            return TranscriptLine(id: line.id, start: start, end: fixedEnd, speaker: line.speaker, text: line.text)
        }
    }

    /// WebVTT cue text must not hold raw `&` or `<`.
    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
