import Foundation

extension MeetingNotesExporter {
    static let noteSuffixes = ["-summary.md", "-transcript.md"]

    /// File name base for a session's export: `<date>-<title>`, or
    /// `<date>-<title>-<time>` when that name already belongs to another
    /// session, so two meetings with one title on one day do not overwrite
    /// each other. A name used by an earlier export of this session is kept,
    /// so the name does not change between exports.
    static func exportBase(
        plain: String,
        timePart: String,
        sessionID: String,
        previous: (notes: [URL], audioNames: [String]),
        in folder: URL,
    ) -> String {
        let timed = plain.hasSuffix("-\(timePart)") ? plain : "\(plain)-\(timePart)"
        let previousBases = Set(previous.notes.compactMap { noteBase(of: $0.lastPathComponent) })
        if previousBases.contains(timed) { return timed }
        if previousBases.contains(plain) { return plain }
        let taken = isTaken(plain, sessionID: sessionID, previousAudio: previous.audioNames, in: folder)
        return taken ? timed : plain
    }

    /// `2026-10-19-standup` for `2026-10-19-standup-summary.md`.
    static func noteBase(of fileName: String) -> String? {
        noteSuffixes.first(where: fileName.hasSuffix).map { String(fileName.dropLast($0.count)) }
    }

    /// True when a note or audio file with this base exists and is not from
    /// this session. A note without a session key (a user's own file) counts
    /// as taken, so it is never overwritten.
    private static func isTaken(
        _ base: String,
        sessionID: String,
        previousAudio: [String],
        in folder: URL,
    ) -> Bool {
        let fm = FileManager.default
        for suffix in noteSuffixes {
            let note = folder.appendingPathComponent(base + suffix)
            if fm.fileExists(atPath: note.path), sessionKey(of: note) != sessionID { return true }
        }
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { $0.hasPrefix("\(base)-audio.") && !previousAudio.contains($0) }
    }

    /// The `transcribeer_session` value in a note's frontmatter.
    private static func sessionKey(of note: URL) -> String? {
        guard let head = try? String(contentsOf: note, encoding: .utf8).prefix(1024),
              head.hasPrefix("---")
        else { return nil }
        let prefix = "\(sessionKey): "
        return head.split(separator: "\n")
            .first { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
    }
}
