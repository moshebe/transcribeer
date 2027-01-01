import SwiftUI

/// Settings → Summarization → Outline: the switch for new meetings and the
/// button that makes outlines for older ones. The button shows the number
/// of meetings and an estimate of tokens and cost first, and queues the
/// jobs only after the user confirms. Nothing starts by itself.
struct OutlineSettingsSection: View {
    @Binding var config: AppConfig
    let save: () -> Void
    var runner: PipelineRunner?

    /// Older meetings that need an outline; `nil` while they are counted.
    @State private var candidates: [OutlineBackfill.Candidate]?
    @State private var showConfirm = false

    private var backend: LLMBackend { LLMBackend.from(config.llmBackend) }
    private var queued: Int { runner?.outlineJobCount ?? 0 }

    var body: some View {
        Section {
            Toggle("Make an outline for each meeting", isOn: Binding(
                get: { config.outlineEnabled },
                set: { config.outlineEnabled = $0; save() },
            ))
            LabeledContent("Older meetings") {
                HStack(spacing: 12) {
                    Text(statusText)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    backfillButton
                }
            }
        } header: {
            Text("Outline")
        } footer: {
            Text(OutlineSettingsText.help)
                .foregroundStyle(.secondary)
        }
        .task(id: "\(config.sessionsDir)|\(queued)") { await count() }
        .confirmationDialog(
            OutlineSettingsText.confirmTitle(count: candidates?.count ?? 0),
            isPresented: $showConfirm,
            titleVisibility: .visible,
        ) {
            Button("Make Outlines", action: start)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    @ViewBuilder
    private var backfillButton: some View {
        if queued > 0 {
            Button("Stop") { runner?.stopOutlineJobs() }
                .help("Stop the outline jobs in the queue")
        } else {
            Button("Make Outlines…") { showConfirm = true }
                .disabled(!config.outlineEnabled || runner == nil || (candidates?.isEmpty ?? true))
                .help(config.outlineEnabled
                    ? "Shows the number of meetings and the estimated cost first"
                    : "Turn on the outline first")
        }
    }

    private var statusText: String {
        if queued > 0 { return OutlineSettingsText.queued(queued) }
        guard let candidates else { return "Counting…" }
        return OutlineSettingsText.missing(candidates.count)
    }

    private var confirmMessage: String {
        let estimate = OutlineBackfill.estimate(candidates ?? [])
        return OutlineBackfill.costText(estimate, backend: backend, model: config.llmModel)
            + " " + OutlineSettingsText.queueNote
    }

    private func count() async {
        let dir = config.sessionsDir
        let found = await Task.detached(priority: .utility) { OutlineBackfill.candidates(sessionsDir: dir) }.value
        guard !Task.isCancelled else { return }
        candidates = found
    }

    private func start() {
        guard let runner, let candidates else { return }
        runner.enqueueOutlines(candidates.map(\.folder), config: config)
    }
}

/// Strings of the outline settings, kept apart so tests can check them.
enum OutlineSettingsText {
    static let help = "The outline lists the topics of a meeting with their times, the decisions and the action "
        + "items, and suggests tags. It is one more call to the summary's AI service after each summary, so it "
        + "about doubles the input tokens of a summary. The sidebar description comes from the same call. "
        + "When old transcripts are cleaned up, outlines stay, like summaries."

    static let queueNote = "The jobs go through the queue. You can stop them there or here."

    static func confirmTitle(count: Int) -> String {
        count == 1 ? "Make an outline for 1 meeting?" : "Make outlines for \(count) meetings?"
    }

    static func missing(_ count: Int) -> String {
        switch count {
        case 0: "Every meeting has an outline"
        case 1: "1 meeting without an outline"
        default: "\(count) meetings without an outline"
        }
    }

    static func queued(_ count: Int) -> String {
        count == 1 ? "1 outline in the queue" : "\(count) outlines in the queue"
    }
}
