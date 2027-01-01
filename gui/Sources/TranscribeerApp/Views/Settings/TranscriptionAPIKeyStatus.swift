import SwiftUI

/// API-key status pill for the Transcription tab. Mirrors `APIKeyStatus`
/// (in `SettingsView.swift`) but reads from `TranscriptionBackend` so
/// summarization and transcription keep separate Keychain slots — Gemini
/// transcription stores an API key while Gemini summarization auths via
/// gcloud ADC.
struct TranscriptionAPIKeyStatus: View {
    let backend: TranscriptionBackend
    let keychainKey: String

    var body: some View {
        let kcPresent = !keychainKey.isEmpty
        let envName = backend.envVar
        let envPresent = envName.map { Self.envHasValue($0) } ?? false
        let altEnvPresent = backend == .gemini && Self.envHasValue("GOOGLE_API_KEY")
        let anyEnvPresent = envPresent || altEnvPresent

        HStack(spacing: 6) {
            icon(keychainPresent: kcPresent, envValuePresent: anyEnvPresent)
            Text(title(keychainPresent: kcPresent, envValuePresent: anyEnvPresent))
                .font(.caption)
            if envPresent, let envName {
                badge(name: envName)
            } else if altEnvPresent {
                badge(name: "GOOGLE_API_KEY")
            }
            Spacer()
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func badge(name: String) -> some View {
        Text("$\(name)")
            .modifier(SettingsBadgeStyle(tint: .green, font: .caption.monospaced()))
            .help("Detected in your login shell environment")
    }

    private func icon(keychainPresent: Bool, envValuePresent: Bool) -> some View {
        let kind: SettingsStatusIcon.Kind
        let label: String
        switch (keychainPresent, envValuePresent) {
        case (true, _):      kind = .ok;      label = "API key stored in Keychain"
        case (false, true):  kind = .ok;      label = "API key from environment"
        case (false, false): kind = .warning; label = "API key missing"
        }
        return SettingsStatusIcon(kind: kind, accessibilityLabel: label)
    }

    private func title(keychainPresent: Bool, envValuePresent: Bool) -> String {
        switch (keychainPresent, envValuePresent) {
        case (true, true):   "Using Keychain (env var present, overridden)"
        case (true, false):  "Stored in Keychain"
        case (false, true):  "Using key from environment"
        case (false, false): "No API key configured"
        }
    }

    private static func envHasValue(_ name: String) -> Bool {
        !(ProcessInfo.processInfo.environment[name]?.isEmpty ?? true)
    }
}
