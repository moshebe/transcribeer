import Foundation
import TranscribeerSessions

/// Writes `transcript.srt` and `transcript.vtt` next to `transcript.txt`
/// for the formats enabled in `integrations.export_formats`.
enum SubtitleExporter {
    /// Formats named in `names`. Unknown names are ignored.
    static func formats(from names: [String]) -> [SubtitleFormat] {
        SubtitleFormat.allCases.filter { names.contains($0.rawValue) }
    }

    /// Brings the subtitle files in line with `transcript`: writes each
    /// enabled format and removes the file of each format that is not enabled.
    /// A failed write removes the old file too, so a subtitle file never
    /// belongs to an older transcript. Never throws: one run-log line per
    /// change says what happened, so a failure cannot fail the pipeline.
    static func export(transcript: String, to session: URL, formatNames: [String]) -> [String] {
        let enabled = formats(from: formatNames)
        let lines = TranscriptParser.parse(transcript)
        return SubtitleFormat.allCases.compactMap { format in
            let url = session.appendingPathComponent(format.fileName)
            guard enabled.contains(format) else { return remove(url, format: format, reason: "format is off") }
            let text = SubtitleFormatter.format(lines, as: format)
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                return "subtitles: wrote \(format.fileName)"
            } catch {
                let removal = remove(url, format: format, reason: "write failed").map { "; \($0)" } ?? ""
                return "subtitles: could not write \(format.fileName) — \(error.localizedDescription)\(removal)"
            }
        }
    }

    /// Removes `url` if it exists. Returns a run-log line, or nil if there was nothing to remove.
    private static func remove(_ url: URL, format: SubtitleFormat, reason: String) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            try FileManager.default.removeItem(at: url)
            return "subtitles: removed \(format.fileName) (\(reason))"
        } catch {
            return "subtitles: could not remove \(format.fileName) — \(error.localizedDescription)"
        }
    }
}
