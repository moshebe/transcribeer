import SwiftUI

/// Above the summary editor when another summary was saved while the user
/// edited (a queued summary that started in a race, or Restore Previous). The text in the editor
/// is not saved; the user copies it, puts it back as the summary, or keeps
/// the summary on disk.
struct SummaryReplacedBanner: View {
    let onCopy: () -> Void
    let onUseText: () -> Void
    let onDiscard: () -> Void

    static let detail = "The summary changed while you edited. "
        + "Use My Text keeps the other summary as the previous version."

    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your text is not saved")
                    .font(.system(size: 12, weight: .semibold))
                Text(Self.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(copied ? "Copied" : "Copy Text") {
                onCopy()
                copied = true
            }
            .controlSize(.small)
            .help("Copy the text in the editor")
            Button("Use My Text", action: onUseText)
                .controlSize(.small)
                .help("Save your text as the summary. The other summary becomes the previous version.")
            Button("Discard", role: .destructive, action: onDiscard)
                .controlSize(.small)
                .help("Close the editor and keep the summary that is there now. Your text is lost.")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your text is not saved. The summary changed while you edited.")
    }
}
