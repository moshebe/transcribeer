import SwiftUI

/// Status view shown for Gemini: reads the local gcloud ADC configuration and
/// tells the user exactly what's missing so they can fix it without leaving
/// the app.
struct GCloudAuthStatus: View {
    @State private var status: GCloudAuth.Status?
    @State private var refreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let status {
                detail(for: status)
            }
        }
        .task { await refresh() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            SettingsStatusIcon(kind: iconKind, accessibilityLabel: headline)
            Text(headline).font(.caption).bold()
            Spacer()
            refreshButton
        }
    }

    @ViewBuilder
    private func detail(for status: GCloudAuth.Status) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let account = status.account {
                row(label: "Account", value: account, ok: true)
            } else if status.gcloudAvailable {
                row(label: "Account", value: "not signed in", ok: false)
            }
            if let project = status.project {
                row(label: "Project", value: project, ok: true)
            } else if status.gcloudAvailable {
                row(label: "Project", value: "not set", ok: false)
            }
            row(
                label: "ADC",
                value: status.hasADC ? "configured" : "missing",
                ok: status.hasADC
            )
        }
        .font(.caption)

        if !status.isReady {
            Text(remediation(for: status))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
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
        .help("Re-read gcloud configuration")
        .accessibilityLabel("Refresh Google Cloud status")
        .disabled(refreshing)
    }

    private var iconKind: SettingsStatusIcon.Kind {
        guard let status else { return .loading }
        return status.isReady ? .ok : .warning
    }

    private var headline: String {
        guard let status else { return "Checking Google Cloud…" }
        if !status.gcloudAvailable { return "gcloud CLI not found" }
        return status.isReady ? "Signed in to Google Cloud" : "Google Cloud auth incomplete"
    }

    private func row(label: String, value: String, ok: Bool) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value).modifier(SettingsBadgeStyle(tint: ok ? .green : .orange, font: .caption.monospaced()))
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private func remediation(for status: GCloudAuth.Status) -> String {
        guard status.gcloudAvailable else {
            return "Install via: brew install --cask google-cloud-sdk"
        }
        let steps = [
            (status.hasADC, "gcloud auth application-default login"),
            (status.project != nil, "gcloud config set project <your-project>"),
            (status.account != nil, "gcloud auth login"),
        ]
            .filter { !$0.0 }
            .map(\.1)
        return steps.isEmpty ? "" : "Run: " + steps.joined(separator: "  &&  ")
    }

    private func refresh() async {
        refreshing = true
        status = await GCloudAuth.status()
        refreshing = false
    }
}
