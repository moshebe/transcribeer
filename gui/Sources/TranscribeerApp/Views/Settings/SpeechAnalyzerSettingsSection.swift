import SwiftUI

/// Transcription-page section for Apple's SpeechAnalyzer engine.
struct SpeechAnalyzerSettingsSection: View {
    var body: some View {
        Section {
            if #available(macOS 26.0, *) {
                Label(
                    "Runs Apple's SpeechAnalyzer on this Mac. Its models download by themselves the first time.",
                    systemImage: "waveform.badge.mic",
                )
                .foregroundStyle(.secondary)
            } else {
                Label(
                    "Needs macOS 26 or later. Update macOS, or choose WhisperKit.",
                    systemImage: "exclamationmark.triangle.fill",
                )
                .foregroundStyle(.orange)
            }
        } header: {
            Text("SpeechAnalyzer")
        } footer: {
            Text("Works for English, Spanish, French, German, Italian, Portuguese, Japanese, Korean, Chinese "
                + "and a few more. **Not for Hebrew**: choose WhisperKit for Hebrew recordings.")
                .foregroundStyle(.secondary)
        }
    }
}
