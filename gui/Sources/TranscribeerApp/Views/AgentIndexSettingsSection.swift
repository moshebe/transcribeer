import SwiftUI

/// Integrations settings: the switch for `index.jsonl`, `AGENTS.md` and
/// `CLAUDE.md` in the sessions folder (`SessionIndexWriter`).
struct AgentIndexSettingsSection: View {
    @Binding var config: AppConfig
    let save: () -> Void

    var body: some View {
        Section {
            Toggle("Keep a meeting index for AI agents", isOn: Binding(
                get: { config.integrations.agentIndexEnabled },
                set: { enabled in
                    config.integrations.agentIndexEnabled = enabled
                    save()
                    SessionIndexWriter.shared.configure(sessionsDir: config.expandedSessionsDir, enabled: enabled)
                },
            ))
            .accessibilityHint("On writes index.jsonl and AGENTS.md in the sessions folder. Off removes them.")
        } footer: {
            Text("index.jsonl in the sessions folder has one line for each meeting: title, time, tags, people "
                + "and description.")
                .foregroundStyle(.secondary)
        }
    }
}
