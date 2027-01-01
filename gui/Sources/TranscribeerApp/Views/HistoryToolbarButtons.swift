import AppKit
import SwiftUI

/// Tray-icon next to the primary action — lets users import an existing
/// audio file (Voice Memos export, Zoom recording, WhatsApp .m4a, anything
/// AVFoundation can decode) as a new session so they can transcribe it
/// without re-recording.
struct ImportAudioToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.arrow.down")
        }
        .help("Import audio file…")
        .accessibilityLabel("Import audio file")
        .keyboardShortcut("i", modifiers: .command)
    }
}

/// Gear icon next to the primary action — opens the Settings scene. Gives
/// users a discoverable in-window entry point instead of relying on the
/// macOS App menu or ⌘, (which aren't obvious if the menu bar extras are
/// hidden behind the notch).
struct SettingsToolbarButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        } label: {
            Image(systemName: "gearshape")
        }
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
        .keyboardShortcut(",", modifiers: .command)
    }
}
