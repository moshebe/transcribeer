import SwiftUI

/// Status row for a subscription backend: is the tool installed, is it signed
/// in, and does the sign-in use the subscription (not an API key).
struct SubscriptionCLIStatusView: View {
    /// The facts the row shows about one tool.
    struct Tool: Sendable {
        var id: String
        var productName: String
        var installHint: String
        var loginCommand: String
        /// The last sentence when the tool is ready, for example what is sent where.
        var readyNote: String
        var status: @Sendable () async -> SubscriptionCLI.Status
    }

    let tool: Tool

    init(tool: Tool) {
        self.tool = tool
    }

    init(tool: SubscriptionCLI) {
        self.tool = Tool(
            id: tool.rawValue,
            productName: tool.productName,
            installHint: tool.installHint,
            loginCommand: tool.loginCommand,
            readyNote: "Summaries use your subscription: no API key and no cost for each summary. "
                + "They count against the usage limits of your plan. "
                + "The transcript is sent to the provider through \(tool.productName).",
            status: { await tool.status() }
        )
    }

    @State private var status: SubscriptionCLI.Status?
    @State private var refreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SettingsStatusIcon(kind: iconKind, accessibilityLabel: headline)
                Text(headline).font(.caption).bold()
                Spacer()
                refreshButton
            }
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .task(id: tool.id) { await refresh() }
    }

    private var refreshButton: some View {
        Button {
            Task { await refresh() }
        } label: {
            if refreshing {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .buttonStyle(.borderless)
        .help("Check \(tool.productName) again")
        .accessibilityLabel("Refresh \(tool.productName) status")
        .disabled(refreshing)
    }

    private var iconKind: SettingsStatusIcon.Kind {
        guard let status else { return .loading }
        return status.isReady ? .ok : .warning
    }

    private var headline: String {
        guard let status else { return "Checking \(tool.productName)…" }
        guard status.executable != nil else { return "\(tool.productName) not found" }
        guard status.signedIn else { return "\(tool.productName) is not signed in" }
        if status.usesAPIKey { return "\(tool.productName) uses an API key" }
        return "\(tool.productName): \(status.detail ?? "signed in")"
    }

    private var explanation: String {
        guard let status else { return "" }
        guard status.executable != nil else {
            return "\(tool.installHint). Then run `\(tool.loginCommand)` in Terminal."
        }
        guard status.signedIn else {
            return "Run `\(tool.loginCommand)` in Terminal and sign in with your subscription."
        }
        if status.usesAPIKey {
            return "Each request would cost money. To use your subscription, sign out, "
                + "then run `\(tool.loginCommand)` and sign in with the subscription account."
        }
        return tool.readyNote
    }

    private func refresh() async {
        refreshing = true
        status = await tool.status()
        refreshing = false
    }
}
