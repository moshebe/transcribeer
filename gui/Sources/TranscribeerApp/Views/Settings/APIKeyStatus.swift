import SwiftUI

/// Status pill under the API key field showing whether the key is sourced
/// from the Keychain or from the shell environment.
///
/// Source of truth mirrors `SummarizationService.requireAPIKey` — Keychain wins
/// over the env var, so the UI labels them accordingly.
struct APIKeyStatus: View {
    let backend: LLMBackend
    let keychainKey: String

    var body: some View {
        if let envVarName = backend.envVar {
            let envPresent = Self.envHasValue(envVarName)
            let kcPresent = !keychainKey.isEmpty
            HStack(spacing: 6) {
                icon(keychainPresent: kcPresent, envValuePresent: envPresent)
                Text(title(keychainPresent: kcPresent, envValuePresent: envPresent))
                    .font(.caption)
                if envPresent {
                    Text("$\(envVarName)")
                        .modifier(SettingsBadgeStyle(tint: .green, font: .caption.monospaced()))
                        .help("Detected in your login shell environment")
                }
                Spacer()
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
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
