import AppKit
import UniformTypeIdentifiers

/// The History window's "Import audio file…" flow: pick one or more audio
/// files and copy each into a new session folder, named from the file.
enum SessionImportPanel {
    struct Outcome {
        /// First session made, to select in the sidebar.
        var firstImported: URL?
        var statusText: String
        /// One line per file that failed.
        var failures: [String]
    }

    /// Show the open panel and import what the user picks. `nil` when the
    /// user cancels.
    @MainActor
    static func run(sessionsDir: String) -> Outcome? {
        let panel = NSOpenPanel()
        panel.title = "Import audio file(s)"
        panel.message = "Select one or more audio recordings to import as sessions."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]

        // Default to wherever audio recordings most commonly live on this
        // Mac: the Voice Memos folder if we can actually read it, else the
        // Desktop (where exports and manual recordings land). Only a default;
        // user can navigate anywhere in the picker.
        panel.directoryURL = SessionImporter.defaultImportDirectory()

        // Block until user picks. .OK = chose at least one file.
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return nil }
        return importFiles(panel.urls, sessionsDir: sessionsDir)
    }

    static func importFiles(_ urls: [URL], sessionsDir: String) -> Outcome {
        var firstImported: URL?
        var imported = 0
        var failed: [String] = []
        for url in urls {
            do {
                let sessionURL = try SessionImporter.importAudio(from: url, sessionsDir: sessionsDir)
                if firstImported == nil { firstImported = sessionURL }
                imported += 1
            } catch {
                failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        guard failed.isEmpty else {
            return Outcome(
                firstImported: firstImported,
                statusText: "Imported \(imported); \(failed.count) failed.",
                failures: failed,
            )
        }
        let text = imported == 1 ? "Imported \"\(urls[0].lastPathComponent)\"." : "Imported \(imported) files."
        return Outcome(firstImported: firstImported, statusText: text, failures: [])
    }
}
