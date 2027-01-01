import AppKit
import SwiftUI

/// The Settings window: a normal window that the user can resize, minimise
/// and zoom, and that keeps its size. The `Settings` scene has a fixed size.
enum SettingsWindow {
    static let id = "settings"
    static let minSize = CGSize(width: 760, height: 520)
    static let defaultSize = CGSize(width: 900, height: 640)
    static let frameAutosaveName = "TranscribeerSettingsWindow"

    /// Show `destination` and bring the window to the front.
    @MainActor
    static func open(
        _ destination: SettingsDestination,
        with openWindow: OpenWindowAction,
        router: SettingsRouter? = nil,
    ) {
        (router ?? .shared).go(to: destination)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }
}

/// A button that opens the Settings window at one page.
struct OpenSettingsButton<Label: View>: View {
    let destination: SettingsDestination
    @ViewBuilder let label: Label
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            SettingsWindow.open(destination, with: openWindow)
        } label: {
            label
        }
    }
}

/// "Settings…" with ⌘, in the app menu, in place of the menu item of the
/// `Settings` scene.
struct SettingsCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                SettingsWindow.open(.lastPage, with: openWindow)
            }
            .keyboardShortcut(",")
        }
    }
}

/// Gives the window a frame autosave name, so macOS keeps its size and place
/// between launches.
struct SettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            window.setFrameAutosaveName(SettingsWindow.frameAutosaveName)
            window.tabbingMode = .disallowed
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
