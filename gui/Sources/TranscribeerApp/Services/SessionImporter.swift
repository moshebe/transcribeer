import Foundation

/// Imports an audio file as a new session. Moved out of `HistoryView` so the
/// view only calls it; the file I/O lives here.
enum SessionImporter {
    /// Create a new session directory for `url` and copy the file in as
    /// `audio.<ext>` (normalising m4a/wav names so the rest of the pipeline
    /// finds it via `SessionManager.audioURL(in:)`). Preserves the original
    /// filename (minus extension) as the session's display name via meta.json.
    static func importAudio(from url: URL, sessionsDir: String) throws -> URL {
        let sessionDir = SessionManager.newSession(sessionsDir: sessionsDir)
        let ext = url.pathExtension.lowercased()
        // SessionManager.audioURL looks for audio.m4a then audio.wav. For any
        // other audio type, fall back to .m4a so AVFoundation still picks it
        // up (it doesn't need the extension to match the container).
        let targetName = (ext == "m4a" || ext == "wav") ? "audio.\(ext)" : "audio.m4a"
        let targetURL = sessionDir.appendingPathComponent(targetName)
        try FileManager.default.copyItem(at: url, to: targetURL)

        // Persist the original filename as the display name.
        let baseName = url.deletingPathExtension().lastPathComponent
        if !baseName.isEmpty {
            SessionManager.setName(sessionDir, baseName)
        }
        return sessionDir
    }

    /// Pick a sensible default starting folder for the import panel. Prefers
    /// a Voice Memos container we can actually read; falls back to Desktop,
    /// then Downloads, then the user's home directory. Readability is checked
    /// via `contentsOfDirectory`, not just existence — the Voice Memos folder
    /// exists on every Mac but is TCC-gated on modern macOS and `fileExists`
    /// wrongly reports it as usable.
    static func defaultImportDirectory() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            home.appendingPathComponent(
                "Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings",
            ),
            home.appendingPathComponent(
                "Library/Containers/com.apple.VoiceMemos/Data/Library/Recordings",
            ),
            home.appendingPathComponent(
                "Library/Application Support/com.apple.voicememos/Recordings",
            ),
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Downloads"),
            home,
        ]
        let fm = FileManager.default
        return candidates.first { (try? fm.contentsOfDirectory(atPath: $0.path)) != nil }
    }
}
