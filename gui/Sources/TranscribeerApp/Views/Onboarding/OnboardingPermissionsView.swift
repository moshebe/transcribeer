import AVFoundation
import SwiftUI

struct OnboardingPermissionsView: View {
    let probe: PermissionsProbe

    var body: some View {
        VStack(spacing: 0) {
            header

            Form {
                Section {
                    ForEach(PermissionsCatalog.requirements) { requirement in
                        permissionCard(requirement, status: probe.status(for: requirement.kind))
                    }
                } footer: {
                    Text("macOS asks for Microphone and System Audio Recording the first time you record.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { probe.startPolling() }
        .onDisappear { probe.stopPolling() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 6) {
            Text("Grant permissions")
                .font(.title2)
                .fontWeight(.semibold)
        }
        .padding(.top, 24)
        .padding(.bottom, 8)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Permission card

    private func permissionCard(_ requirement: PermissionRequirement, status: PermissionStatus) -> some View {
        HStack(spacing: 12) {
            Image(systemName: requirement.icon)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(requirement.title)
                    .font(.body)
                Text(requirement.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if status == .granted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Granted")
            } else {
                Button(buttonTitle(for: requirement.kind, status: status)) {
                    grant(requirement, status: status)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.vertical, 4)
    }

    private func buttonTitle(for kind: PermissionKind, status: PermissionStatus) -> String {
        if kind == .microphone, status == .notDetermined { return "Allow" }
        return "Open Settings"
    }

    /// The user clicked the button, so a prompt is fine here. Only the
    /// microphone has an API to ask. For the other permissions the pane in
    /// System Settings is the place.
    private func grant(_ requirement: PermissionRequirement, status: PermissionStatus) {
        if requirement.kind == .microphone, status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return
        }
        guard let url = URL(string: requirement.settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }
}
