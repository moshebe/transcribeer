import Foundation
import Testing
@testable import TranscribeerApp

struct MCPClientSetupTests {
    static let installed = "/Applications/Transcribeer.app/Contents/MacOS/transcribeer-mcp"

    @Test("The server path is next to the app binary in Contents/MacOS")
    func serverPath() {
        let app = URL(fileURLWithPath: "/Applications/Transcribeer.app/Contents/MacOS/TranscribeerApp")
        #expect(MCPClientSetup.serverURL(appExecutable: app)?.path == Self.installed)
        #expect(MCPClientSetup.serverURL(appExecutable: nil) == nil)
    }

    @Test("The Claude Code command adds the server by path")
    func claudeCodeCommand() {
        #expect(
            MCPClientSetup.claudeCodeCommand(serverPath: Self.installed)
                == "claude mcp add transcribeer -- /Applications/Transcribeer.app/Contents/MacOS/transcribeer-mcp",
        )
    }

    @Test("A path with spaces or quotes is one shell word")
    func shellQuoting() {
        #expect(MCPClientSetup.shellQuoted("/Users/a b/x") == "'/Users/a b/x'")
        #expect(MCPClientSetup.shellQuoted("/tmp/it's") == #"'/tmp/it'\''s'"#)
        #expect(MCPClientSetup.shellQuoted("/tmp/$(rm)") == "'/tmp/$(rm)'")
    }

    @Test("The JSON snippet is an mcpServers entry with the command path")
    func jsonSnippet() throws {
        let text = MCPClientSetup.jsonSnippet(serverPath: Self.installed)
        #expect(text.contains(Self.installed), "slashes are not escaped")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let servers = try #require(json["mcpServers"] as? [String: Any])
        let server = try #require(servers["transcribeer"] as? [String: Any])
        #expect(server["command"] as? String == Self.installed)
        #expect((server["args"] as? [String])?.isEmpty == true)
    }
}
