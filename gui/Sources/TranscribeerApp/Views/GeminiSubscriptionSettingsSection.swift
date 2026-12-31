import SwiftUI

/// Settings for the `gemini_subscription` transcription backend: the model
/// and the status of the Antigravity CLI (`agy`).
struct GeminiSubscriptionSettingsSection: View {
    @Binding var model: String
    var save: () -> Void

    /// Model ids from `agy models`. They are code names that change with
    /// releases, so the list is read from the tool, not kept in the app.
    @State private var models: [(id: String, name: String)] = []
    @State private var quota: AntigravityCLI.Quota?

    private static let statusTool = SubscriptionCLIStatusView.Tool(
        id: "agy",
        productName: AntigravityCLI.productName,
        installHint: AntigravityCLI.installHint,
        loginCommand: AntigravityCLI.loginCommand,
        readyNote: "Transcription uses your Google plan: no API key and no cost for each request. "
            + "It counts against the usage limits of your plan. "
            + "The audio is sent to Google through \(AntigravityCLI.productName).",
        status: { await AntigravityCLI.status() }
    )

    var body: some View {
        Section {
            Picker("Model", selection: Binding(
                get: { model.isEmpty ? AntigravityCLI.defaultModelName : model },
                set: { model = $0; save() },
            )) {
                Text("Default (agy selects)").tag(AntigravityCLI.defaultModelName)
                ForEach(models, id: \.id) { entry in
                    Text(entry.name).tag(entry.id)
                }
                if !isKnown(model) {
                    Text(model).tag(model)
                }
            }
            .pickerStyle(.menu)
            SubscriptionCLIStatusView(tool: Self.statusTool)
            if let quota {
                LabeledContent("Weekly limit remaining") {
                    Text(quotaText(quota)).monospacedDigit()
                }
                .font(.caption)
            }
        } header: {
            Text("Gemini (Google subscription) settings")
        } footer: {
            Text(
                "Runs the Antigravity CLI once for each 10-minute chunk, with its tools turned off except "
                    + "reading that chunk. To sign in, run `\(AntigravityCLI.loginCommand)` in Terminal."
            )
            .foregroundStyle(.secondary)
        }
        .task {
            models = await AntigravityCLI.models()
            if let executable = AntigravityCLI.locate() {
                quota = await AntigravityCLI.quota(executable: executable)
            }
        }
    }

    private func quotaText(_ quota: AntigravityCLI.Quota) -> String {
        let percent = "\(Int((quota.remaining * 100).rounded()))%"
        guard let reset = quota.resetsAt.flatMap({ try? Date($0, strategy: .iso8601) }) else { return percent }
        return "\(percent), resets \(reset.formatted(date: .abbreviated, time: .shortened))"
    }

    private func isKnown(_ id: String) -> Bool {
        id.isEmpty || id == AntigravityCLI.defaultModelName || models.contains { $0.id == id }
    }
}
