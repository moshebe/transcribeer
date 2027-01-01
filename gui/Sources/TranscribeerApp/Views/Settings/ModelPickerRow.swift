import SwiftUI

/// Whisper-model picker row (label + status badges). Used both as the picker's
/// collapsed label and inside its menu — duplicating the layout in two
/// places would drift over time.
struct ModelPickerRow: View {
    let entry: WhisperModelEntry

    var body: some View {
        HStack(spacing: 6) {
            Text(entry.displayName)
            if entry.isRecommendedDefault {
                Text("default").modifier(SettingsBadgeStyle(tint: .accentColor))
            }
            if entry.isDownloaded {
                Text("downloaded").modifier(SettingsBadgeStyle(tint: .green))
            }
            if entry.isDisabled {
                Text("unsupported").modifier(SettingsBadgeStyle(tint: .secondary))
            }
        }
    }
}
