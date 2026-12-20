import Foundation
import TranscribeerSessions

/// Writes `transcript.srt` and `transcript.vtt` next to `transcript.txt`
/// for the formats enabled in `integrations.export_formats`.
enum SubtitleExporter {
    /// Formats named in `names`. Unknown names are ignored.
    static func formats(from names: [String]) -> [SubtitleFormat] {
        SubtitleFormat.allCases.filter { names.contains($0.rawValue) }
    }

    /// Writes each enabled format from `transcript`. Never throws: one run-log
    /// line per format says what happened, so a failed write cannot fail the pipeline.
    static func export(transcript: String, to session: URL, formatNames: [String]) -> [String] {
        let enabled = formats(from: formatNames)
        guard !enabled.isEmpty else { return [] }
        let lines = TranscriptParser.parse(transcript)
        return enabled.map { format in
            let text = SubtitleFormatter.format(lines, as: format)
            do {
                try text.write(to: session.appendingPathComponent(format.fileName), atomically: true, encoding: .utf8)
                return "subtitles: wrote \(format.fileName)"
            } catch {
                return "subtitles: could not write \(format.fileName) — \(error.localizedDescription)"
            }
        }
    }
}
