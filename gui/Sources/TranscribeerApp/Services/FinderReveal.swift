import AppKit

/// One label and one behaviour for every "Show in Finder" control: open a
/// Finder window with the session folder selected.
enum FinderReveal {
    static let label = "Show in Finder"

    @MainActor
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
