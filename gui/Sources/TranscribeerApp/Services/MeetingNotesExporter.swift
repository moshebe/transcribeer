import Foundation
import TranscribeerSessions
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "meeting-notes-export")

/// Mirrors a session's summary and transcript into a user folder as
/// `YYYY-MM-DD-<name>-summary.md` / `-transcript.md` with YAML frontmatter,
/// so tools outside the app (an Obsidian vault, a notes repo) can pick them up.
///
/// Each file carries a `transcribeer_session` key. A name that belongs to
/// another session gets the session time added (see `exportBase`).
/// Re-exporting a session
/// replaces the files carrying its key, so renames and re-summaries don't
/// pile up. The audio copy they name is replaced only by a new copy of the
/// local recording, never just deleted.
///
/// With `exportIncludeAudio` the recording is copied too, which turns the
/// folder into a backup — point it at an iCloud Drive or Google Drive folder
/// and the provider's own app uploads it.
enum MeetingNotesExporter {
    enum ExportError: LocalizedError {
        case folderMissing(String)

        var errorDescription: String? {
            switch self {
            case let .folderMissing(path): "Export folder not found: \(path)"
            }
        }
    }

    static let sessionKey = "transcribeer_session"
    /// Frontmatter key naming the exported audio copy, so it is replaced
    /// along with the notes.
    static let audioKey = "audio"

    /// Export when enabled in `config`. Returns a line for the session's
    /// `run.log`, or `nil` when export is off. Never throws: export is a side
    /// effect, not a pipeline step.
    static func exportIfEnabled(session: URL, config: AppConfig) -> String? {
        let integ = config.integrations
        guard integ.exportFolderEnabled, !integ.exportFolderPath.isEmpty else { return nil }
        let folder = URL(fileURLWithPath: (integ.exportFolderPath as NSString).expandingTildeInPath)
        do {
            let written = try export(session: session, to: folder, includeAudio: integ.exportIncludeAudio)
            return "export: wrote " + written.map(\.lastPathComponent).joined(separator: ", ")
        } catch {
            logger.error("export failed: \(error.localizedDescription, privacy: .private)")
            return "export failed: \(error.localizedDescription)"
        }
    }

    @discardableResult
    static func export(session: URL, to folder: URL, includeAudio: Bool = false) throws -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            throw ExportError.folderMissing(folder.path)
        }

        let sessionID = session.lastPathComponent
        let title = SessionManager.displayName(session)
        let date = sessionDate(sessionID)
        let timePart = sessionID.hasPrefix(date) ? String(sessionID.dropFirst(date.count + 1)) : sessionID
        let previous = try previousExports(of: sessionID, in: folder)
        let base = exportBase(
            plain: "\(date)-\(slug(title, fallback: "meeting-\(timePart)"))",
            timePart: timePart,
            sessionID: sessionID,
            previous: previous,
            in: folder,
        )
        let meta = SessionManager.readMeta(session)
        let language = meta["detected_language"] as? String ?? meta["language"] as? String
        let header = Header(title: title, date: date, language: language, sessionID: sessionID)

        let summary = nonEmptyContents(of: session.appendingPathComponent("summary.md"))
        let transcript = nonEmptyContents(of: session.appendingPathComponent("transcript.txt"))
            .map(SpeakerNames(meta: meta).apply(to:))
        let transcriptName = "\(base)-transcript.md"

        var written: [URL] = []
        let audioName = try exportAudio(
            from: includeAudio ? SessionManager.audioURL(in: session) : nil,
            base: base,
            previous: previous.audioNames,
            in: folder,
            written: &written,
        )
        let audioExtra = audioName.map { ["\(audioKey): \($0)"] } ?? []

        if let summary {
            let note = frontmatter(
                header,
                suffix: "summary",
                extra: (transcript == nil ? [] : ["transcript: \(transcriptName)"]) + audioExtra
            ) + "\n# \(title) - Summary\n\n" + summary
            let dest = folder.appendingPathComponent("\(base)-summary.md")
            try note.write(to: dest, atomically: true, encoding: .utf8)
            written.append(dest)
        }
        if let transcript {
            let note = frontmatter(header, suffix: "transcript", extra: audioExtra)
                + "\n# \(title) - Transcript\n\n" + transcript
            let dest = folder.appendingPathComponent(transcriptName)
            try note.write(to: dest, atomically: true, encoding: .utf8)
            written.append(dest)
        }
        // Old notes go only after the new ones are written; a note with the
        // same name was already replaced in place.
        let kept = Set(written.map(\.lastPathComponent))
        for note in previous.notes where !kept.contains(note.lastPathComponent) {
            try FileManager.default.removeItem(at: note)
        }
        return written
    }

    /// Copy the local recording as `<base>-audio.<ext>` and return the name
    /// the notes reference. An older copy is removed only after a new copy
    /// was written from local audio. Without local audio (retention removed
    /// it, or audio export is off) the older copy can be the only one left,
    /// so it stays and the notes keep naming it.
    private static func exportAudio(
        from audio: URL?,
        base: String,
        previous: [String],
        in folder: URL,
        written: inout [URL],
    ) throws -> String? {
        let fm = FileManager.default
        guard let audio else {
            return previous.first { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        }
        let name = "\(base)-audio.\(audio.pathExtension)"
        let dest = folder.appendingPathComponent(name)
        // Copy next to the destination first, so a failed copy keeps the old one.
        let temp = folder.appendingPathComponent(".\(name).\(UUID().uuidString).partial")
        try fm.copyItem(at: audio, to: temp)
        do {
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: dest)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        written.append(dest)
        for old in previous where old != name {
            try? fm.removeItem(at: folder.appendingPathComponent(old))
        }
        return name
    }

    // MARK: - Helpers

    struct Header {
        let title: String
        let date: String
        let language: String?
        let sessionID: String
    }

    static func frontmatter(_ header: Header, suffix: String, extra: [String] = []) -> String {
        var lines = [
            "---",
            "title: \(yamlQuoted("\(header.title) - \(suffix)"))",
            "date: \(header.date)",
            "source: transcribeer",
        ]
        if let language = header.language, !language.isEmpty, language != "auto" {
            lines.append("language: \(language)")
        }
        lines += extra
        lines += ["\(sessionKey): \(header.sessionID)", "---", ""]
        return lines.joined(separator: "\n")
    }

    private static func nonEmptyContents(of url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    /// Session folders are named `YYYY-MM-DD-HHMM[-n]`; fall back to today.
    static func sessionDate(_ sessionID: String) -> String {
        let prefix = String(sessionID.prefix(10))
        if prefix.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil { return prefix }
        return Date().formatted(.iso8601.year().month().day())
    }

    /// Lowercase ASCII words joined by `-`. Names with no ASCII letters
    /// (e.g. Hebrew titles) use `fallback` so the filename stays stable.
    static func slug(_ title: String, fallback: String) -> String {
        let words = title.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").inverted)
            .filter { !$0.isEmpty }
        let slug = words.joined(separator: "-")
        return slug.isEmpty ? fallback : String(slug.prefix(60))
    }

    private static func yamlQuoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Notes from an earlier export of this session, and the audio copies
    /// they name. Only files whose frontmatter names this exact session count.
    private static func previousExports(
        of sessionID: String,
        in folder: URL,
    ) throws -> (notes: [URL], audioNames: [String]) {
        let marker = "\(sessionKey): \(sessionID)"
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var notes: [URL] = []
        var audioNames: [String] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "md" {
            guard let head = try? String(contentsOf: file, encoding: .utf8).prefix(1024),
                  head.hasPrefix("---")
            else { continue }
            let lines = head.split(separator: "\n")
            guard lines.contains(where: { $0 == marker }) else { continue }
            notes.append(file)
            // A bare filename only, so a crafted note can't point outside `folder`.
            if let audioLine = lines.first(where: { $0.hasPrefix("\(audioKey): ") }) {
                let name = String(audioLine.dropFirst(audioKey.count + 2))
                if !name.isEmpty, !name.contains("/"), name != ".", name != "..", !audioNames.contains(name) {
                    audioNames.append(name)
                }
            }
        }
        return (notes, audioNames)
    }
}
