import SwiftUI
import TranscribeerCore

/// "Detected: <language>" chip under the session header, with a menu to
/// re-transcribe in another language. Extracted from `SessionDetailView`
/// to keep that file within SwiftLint's size limits.
struct DetectedLanguageChip: View {
    let language: String
    let onTranscribe: (SessionDetailView.TranscribeRequest) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "waveform")
                .foregroundStyle(.secondary)
                .font(.caption)
            Text("Detected: \(TranscriptionLanguage.displayName(for: language))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Menu {
                Button("Re-transcribe as Hebrew") {
                    onTranscribe(.init(language: TranscriptionLanguage.hebrew.rawValue, backend: nil))
                }
                Button("Re-transcribe as English") {
                    onTranscribe(.init(language: TranscriptionLanguage.english.rawValue, backend: nil))
                }
                Button("Re-transcribe (auto-detect)") {
                    onTranscribe(.init(language: nil, backend: nil))
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }
}
