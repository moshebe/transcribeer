import SwiftUI

/// Small "Copy" button. After a successful copy it shows "Copied" with a
/// check mark for a short time, then returns to "Copy".
///
/// With `choices`, it is a split button: a click copies the default way, and
/// the arrow opens a menu with the other ways ("Copy as Markdown", …).
struct CopyButton: View {
    /// One more way to copy, in the button's menu.
    struct Choice: Identifiable {
        let title: String
        /// Copies and returns `true` when something went on the pasteboard.
        let copy: () -> Bool

        var id: String { title }
    }

    let title: String
    /// Copies and returns `true` when something went on the pasteboard. Called
    /// at click time, so streaming text stays current.
    let copy: () -> Bool
    var choices: [Choice] = []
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
        control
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

    @ViewBuilder
    private var control: some View {
        if choices.isEmpty {
            Button { run(copy) } label: { label }
        } else {
            Menu {
                Button(title) { run(copy) }
                ForEach(choices) { choice in
                    Button(choice.title) { run(choice.copy) }
                }
            } label: {
                label
            } primaryAction: {
                run(copy)
            }
            .fixedSize()
            .accessibilityHint("Open the menu for other formats")
        }
    }

    private var label: some View {
        Label(
            showCopied ? "Copied" : title,
            systemImage: showCopied ? "checkmark" : "doc.on.doc",
        )
    }

    private func run(_ action: () -> Bool) {
        guard action() else { return }
        showCopied = true
        copiedToken += 1
    }
}
