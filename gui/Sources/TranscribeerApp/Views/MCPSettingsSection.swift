import AppKit
import SwiftUI

/// Integrations settings: how to add the read-only `transcribeer-mcp`
/// server to an AI assistant. Shows the server path and copies the setup
/// text; it changes no files.
struct MCPSettingsSection: View {
    private enum CopiedItem {
        case command
        case json
    }

    @State private var copied: CopiedItem?

    private let serverURL = MCPClientSetup.serverURL()

    private var serverPath: String { serverURL?.path ?? MCPClientSetup.binaryName }

    private var serverExists: Bool {
        serverURL.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false
    }

    var body: some View {
        Section {
            LabeledContent("Server") {
                Text(serverPath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }

            if !serverExists {
                Label(
                    "This build has no \(MCPClientSetup.binaryName). Build the app bundle with make build-dev.",
                    systemImage: "exclamationmark.triangle",
                )
                .foregroundStyle(.orange)
            }

            HStack {
                Button(copied == .command ? "Copied" : "Copy Claude Code command") {
                    copy(MCPClientSetup.claudeCodeCommand(serverPath: serverPath), as: .command)
                }
                Button(copied == .json ? "Copied" : "Copy JSON for Claude Desktop / Cursor") {
                    copy(MCPClientSetup.jsonSnippet(serverPath: serverPath), as: .json)
                }
            }
            .disabled(!serverExists)
        } header: {
            Text("AI assistants (MCP)")
        } footer: {
            Text("Lets an AI assistant such as Claude Desktop, Claude Code or Cursor answer questions about "
                + "your recorded meetings. The assistant gets read access to all your meetings: titles, "
                + "notes, summaries and transcripts.")
                .foregroundStyle(.secondary)
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = nil
        }
    }

    private func copy(_ text: String, as item: CopiedItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = item
    }
}
