import SwiftUI
import TranscribeerCore

/// The detected language in the session header, with a menu to
/// re-transcribe in another language. Extracted from `SessionDetailView`
/// to keep that file within SwiftLint's size limits.
struct DetectedLanguageChip: View {
    let language: String
    let onTranscribe: (SessionDetailView.TranscribeRequest) -> Void

    var body: some View {
        Menu {
            ForEach(Choice.allCases, id: \.self) { choice in
                Button(choice.title) { onTranscribe(choice.request) }
            }
        } label: {
            Text(TranscriptionLanguage.displayName(for: language))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Detected language. Open the menu to transcribe again in another one.")
        .accessibilityLabel("Detected language: \(TranscriptionLanguage.displayName(for: language))")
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
