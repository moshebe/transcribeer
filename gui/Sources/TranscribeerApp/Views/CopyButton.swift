import SwiftUI

/// Small "Copy" button. After a successful copy it shows "Copied" with a
/// check mark for a short time, then returns to "Copy".
struct CopyButton: View {
    let title: String
    /// Text to copy. Read at click time, so streaming text stays current.
    let text: () -> String
    var isDisabled = false
    var help = "Copy to clipboard"

    /// Copy is allowed when there is text and no run is still writing it.
    static func canCopy(text: String, isBusy: Bool) -> Bool {
        !isBusy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @State private var copiedToken = 0
    @State private var showCopied = false

    /// How long the "Copied" state stays visible.
    private static let confirmationDuration: Duration = .seconds(1.5)

    var body: some View {
        Button {
            if ClipboardCopier.copy(text()) {
                showCopied = true
                copiedToken += 1
            }
        } label: {
            Label(
                showCopied ? "Copied" : title,
                systemImage: showCopied ? "checkmark" : "doc.on.doc",
            )
        }
        .controlSize(.small)
        .disabled(isDisabled)
        .help(help)
        // Each copy restarts the timer; a newer copy cancels the older task.
        .task(id: copiedToken) {
            guard copiedToken > 0 else { return }
            try? await Task.sleep(for: Self.confirmationDuration)
            if !Task.isCancelled { showCopied = false }
        }
    }
}
