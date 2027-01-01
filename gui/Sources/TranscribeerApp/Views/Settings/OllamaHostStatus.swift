import SwiftUI

/// Live reachability check for the configured Ollama host.
///
/// Probes `GET <host>/api/version` whenever the host string changes (debounced
/// via `task(id:)`) and renders a status pill matching the API key one so the
/// Summarization tab has consistent UX across backends.
struct OllamaHostStatus: View {
    let host: String

    enum Probe: Equatable {
        case checking
        case reachable(version: String?)
        case unreachable(reason: String)
        case invalidURL
    }

    @State private var probe: Probe = .checking

    var body: some View {
        HStack(spacing: 6) {
            SettingsStatusIcon(kind: iconKind, accessibilityLabel: iconAccessibilityLabel)
            Text(title).font(.caption)
            if let badge {
                Text(badge).modifier(SettingsBadgeStyle(tint: badgeTint, font: .caption.monospaced()))
            }
            Spacer()
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .task(id: host) { await runProbe() }
    }

    private var iconKind: SettingsStatusIcon.Kind {
        switch probe {
        case .checking: .loading
        case .reachable: .ok
        case .unreachable: .warning
        case .invalidURL: .error
        }
    }

    private var iconAccessibilityLabel: String {
        switch probe {
        case .checking: "Checking Ollama"
        case .reachable: "Ollama reachable"
        case .unreachable: "Ollama unreachable"
        case .invalidURL: "Invalid Ollama host URL"
        }
    }

    private var title: String {
        switch probe {
        case .checking: "Checking Ollama…"
        case .reachable: isLocalhost ? "Running locally" : "Reachable"
        case let .unreachable(reason): "Not reachable — \(reason)"
        case .invalidURL: "Invalid host URL"
        }
    }

    private var badge: String? {
        switch probe {
        case let .reachable(version?): "v\(version)"
        case .reachable: isLocalhost ? "localhost" : hostDisplay
        default: nil
        }
    }

    private var badgeTint: Color {
        switch probe {
        case .reachable: .green
        default: .secondary
        }
    }

    private var isLocalhost: Bool {
        guard let h = OllamaHost.baseURL(host)?.host else { return false }
        return h == "localhost" || h == "127.0.0.1" || h == "::1"
    }

    private var hostDisplay: String {
        OllamaHost.baseURL(host)?.host ?? host
    }

    private func runProbe() async {
        probe = .checking
        guard let base = OllamaHost.baseURL(host) else {
            probe = .invalidURL
            return
        }
        var request = URLRequest(url: base.appendingPathComponent("api/version"))
        request.timeoutInterval = 2

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                probe = .unreachable(reason: "no HTTP response")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                probe = .unreachable(reason: "HTTP \(http.statusCode)")
                return
            }
            probe = .reachable(version: parseVersion(data))
        } catch let error as URLError {
            probe = .unreachable(reason: Self.describe(error))
        } catch {
            probe = .unreachable(reason: error.localizedDescription)
        }
    }

    private static func describe(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: "timed out"
        case .cannotConnectToHost: "connection refused"
        default: error.localizedDescription
        }
    }

    private func parseVersion(_ data: Data) -> String? {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["version"] as? String
    }
}
