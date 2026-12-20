import Foundation

/// What the user copies into an AI assistant to add the `transcribeer-mcp`
/// server. The app never edits other apps' config files.
enum MCPClientSetup {
    /// Name the server gets in the assistant's configuration.
    static let serverName = "transcribeer"
    static let binaryName = "transcribeer-mcp"

    /// The server binary next to the app binary (`Contents/MacOS` in the
    /// bundle, the build folder in a `swift run` build).
    static func serverURL(appExecutable: URL? = Bundle.main.executableURL) -> URL? {
        appExecutable?.deletingLastPathComponent().appendingPathComponent(binaryName)
    }

    /// `claude mcp add transcribeer -- <path>`.
    static func claudeCodeCommand(serverPath: String) -> String {
        "claude mcp add \(serverName) -- \(shellQuoted(serverPath))"
    }

    /// An `mcpServers` entry, the format of Claude Desktop's
    /// `claude_desktop_config.json` and Cursor's `mcp.json`.
    static func jsonSnippet(serverPath: String) -> String {
        let config: [String: Any] = [
            "mcpServers": [serverName: ["command": serverPath, "args": [String]()]],
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: config,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes],
        ) else { return "" }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    /// `path` as one shell word: unchanged when it has only safe characters,
    /// else in single quotes.
    static func shellQuoted(_ path: String) -> String {
        let safe = CharacterSet(charactersIn: "/._-+:@%,=")
            .union(.alphanumerics)
        if !path.isEmpty, path.unicodeScalars.allSatisfy({ safe.contains($0) && $0.isASCII }) {
            return path
        }
        return "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
