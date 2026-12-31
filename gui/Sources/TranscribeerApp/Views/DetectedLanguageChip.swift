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
                ForEach(Choice.allCases, id: \.self) { choice in
                    Button(choice.title) { onTranscribe(choice.request) }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Change language")
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }

    /// The re-transcribe options in the chip menu.
    enum Choice: CaseIterable {
        case hebrew, english, autoDetect

        var title: String {
            switch self {
            case .hebrew: "Re-transcribe as Hebrew"
            case .english: "Re-transcribe as English"
            case .autoDetect: "Re-transcribe (auto-detect)"
            }
        }

        /// Auto-detect sends "auto". A `nil` language means "use the
        /// Settings language", which can be a fixed language.
        var request: SessionDetailView.TranscribeRequest {
            let language: TranscriptionLanguage = switch self {
            case .hebrew: .hebrew
            case .english: .english
            case .autoDetect: .auto
            }
            return .init(language: language.rawValue, backend: nil)
        }
    }
}
