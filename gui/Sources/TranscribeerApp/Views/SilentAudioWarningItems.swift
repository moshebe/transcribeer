import SwiftUI

/// Menu bar menu rows that warn while recording when a source is silent.
/// Shows nothing while every source has sound.
struct SilentAudioWarningItems: View {
    let watcher: SilentAudioWatcher

    var body: some View {
        let silent = SilentSource.allCases.filter(watcher.silentSources.contains)
        if !silent.isEmpty {
            ForEach(silent, id: \.self) { source in
                Text(source.menuText)
            }
            Text("Recording continues.")
            Divider()
        }
    }
}
