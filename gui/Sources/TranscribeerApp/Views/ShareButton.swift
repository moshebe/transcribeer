import AppKit
import SwiftUI

/// Opens the macOS share menu (Mail, Messages, Notes, AirDrop, …) under the
/// button, with the items that `items` gives at click time.
struct ShareButton: View {
    let items: () -> [Any]
    var isDisabled = false
    var help = "Share"

    @State private var anchor = Anchor()

    var body: some View {
        Button(action: show) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel("Share")
        .background(AnchorView(anchor: anchor))
    }

    private func show() {
        guard let view = anchor.view else { return }
        let shared = items()
        guard !shared.isEmpty else { return }
        NSSharingServicePicker(items: shared).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
}

// MARK: - Anchor

/// The AppKit view under the button: the share menu opens next to it.
private final class Anchor {
    weak var view: NSView?
}

private struct AnchorView: NSViewRepresentable {
    let anchor: Anchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}
