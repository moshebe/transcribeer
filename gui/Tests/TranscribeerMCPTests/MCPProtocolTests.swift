import Foundation
import Testing
@testable import TranscribeerMCP

/// JSON-RPC and MCP lifecycle, driven in-process through `MCPServer.handle`.
struct MCPProtocolTests {
    let harness = ServerHarness(root: PinnedSessions.folder)

    static func error(_ reply: [String: Any]) -> (code: Int?, message: String?) {
        let error = reply["error"] as? [String: Any]
        return (error?["code"] as? Int, error?["message"] as? String)
    }

    // MARK: - Legacy (initialize) era

    @Test(
        "initialize answers with the client's version when it is supported",
        arguments: ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"],
    )
    func initializeSupportedVersion(version: String) throws {
        let reply = try harness.request("initialize", params: [
            "protocolVersion": version,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "test", "version": "1"],
        ])
        #expect(reply["id"] as? Int == 1)
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == version)
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
        let info = try #require(result["serverInfo"] as? [String: Any])
        #expect(info["name"] as? String == "transcribeer-mcp")
        #expect(info["version"] as? String == "test")
        #expect(result["resultType"] == nil, "legacy results keep their legacy shape")
    }

    @Test(
        "initialize with an unknown or modern version answers with the newest legacy version",
        arguments: ["1999-01-01", "2026-07-28"],
    )
    func initializeOtherVersion(version: String) throws {
        let reply = try harness.request("initialize", params: ["protocolVersion": version, "capabilities": [:]])
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-11-25")
    }

    @Test("initialize without protocolVersion is invalid params")
    func initializeWithoutVersion() throws {
        let reply = try harness.request("initialize", params: [:])
        #expect(Self.error(reply).code == -32_602)
    }

    @Test("The full legacy handshake: initialize, initialized, ping, tools/list")
    func legacyHandshake() throws {
        _ = try harness.request("initialize", params: ["protocolVersion": "2025-06-18", "capabilities": [:]])
        #expect(try harness.send(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        let ping = try harness.request("ping", id: "p-1")
        #expect(ping["id"] as? String == "p-1")
        #expect((ping["result"] as? [String: Any])?.isEmpty == true)
        let list = try harness.request("tools/list", id: 2)
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == [
            "list_meetings", "get_meeting", "search_meetings", "list_action_items",
        ])
    }

    @Test("Every tool has a description, an object input schema and read-only annotations")
    func toolDefinitions() throws {
        let list = try harness.request("tools/list")
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        for tool in tools {
            #expect((tool["description"] as? String)?.count ?? 0 > 80, "\(tool["name"] ?? "")")
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            #expect(schema["type"] as? String == "object")
            #expect(schema["additionalProperties"] as? Bool == false)
            #expect((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true)
        }
    }

    @Test("A 2024-11-05 session gets text content only; newer versions also get structuredContent")
    func structuredContentByVersion() throws {
        _ = try harness.request("initialize", params: ["protocolVersion": "2024-11-05", "capabilities": [:]])
        let old = try harness.callTool("list_meetings")
        #expect(old["structuredContent"] == nil)
        #expect(ServerHarness.text(of: old)?.contains("Budget review") == true)

        _ = try harness.request("initialize", params: ["protocolVersion": "2025-06-18", "capabilities": [:]])
        let new = try harness.callTool("list_meetings")
        #expect((new["structuredContent"] as? [String: Any])?["total"] as? Int == 6)
    }

    // MARK: - Modern (per-request _meta) era

    @Test("server/discover lists the modern version, tools, server info and cache hints")
    func discover() throws {
        let reply = try harness.request("server/discover", params: ["_meta": ServerHarness.modernMeta])
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["resultType"] as? String == "complete")
        #expect(result["supportedVersions"] as? [String] == ["2026-07-28"])
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect(result["ttlMs"] as? Int ?? -1 >= 0)
        #expect(result["cacheScope"] as? String == "public")
        let meta = try #require(result["_meta"] as? [String: Any])
        let info = try #require(meta["io.modelcontextprotocol/serverInfo"] as? [String: Any])
        #expect(info["name"] as? String == "transcribeer-mcp")
    }

    @Test("server/discover without _meta is invalid params, so a legacy-only probe fails clearly")
    func discoverWithoutMeta() throws {
        #expect(Self.error(try harness.request("server/discover")).code == -32_602)
    }

    @Test("A modern request works without initialize and gets resultType and serverInfo")
    func modernToolCall() throws {
        let result = try harness.callTool("list_meetings", meta: ServerHarness.modernMeta)
        #expect(result["resultType"] as? String == "complete")
        #expect(result["isError"] as? Bool == false)
        #expect((result["structuredContent"] as? [String: Any])?["total"] as? Int == 6)
        #expect((result["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] != nil)

        let list = try harness.request("tools/list", params: ["_meta": ServerHarness.modernMeta])
        let listResult = try #require(list["result"] as? [String: Any])
        #expect(listResult["resultType"] as? String == "complete")
        #expect(listResult["cacheScope"] as? String == "public")
    }

    @Test("A modern request with an unsupported version gets UnsupportedProtocolVersionError")
    func unsupportedModernVersion() throws {
        var meta = ServerHarness.modernMeta
        meta["io.modelcontextprotocol/protocolVersion"] = "2099-01-01"
        let reply = try harness.request("tools/list", params: ["_meta": meta])
        #expect(Self.error(reply).code == -32_022)
        let data = try #require((reply["error"] as? [String: Any])?["data"] as? [String: Any])
        #expect(data["supported"] as? [String] == ["2026-07-28"])
        #expect(data["requested"] as? String == "2099-01-01")
    }

    @Test("A modern request without clientCapabilities is invalid params")
    func missingClientCapabilities() throws {
        let meta = ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]
        #expect(Self.error(try harness.request("tools/list", params: ["_meta": meta])).code == -32_602)
    }

    // MARK: - JSON-RPC errors

    @Test("Bad JSON gets a parse error with a null id, and the loop goes on")
    func badJSON() throws {
        let reply = try #require(harness.send(line: "{\"jsonrpc\": \"2.0\", \"id\": 1, ") as? [String: Any])
        #expect(Self.error(reply).code == -32_700)
        #expect(reply["id"] is NSNull)
        #expect(try harness.request("ping")["result"] != nil)
    }

    @Test(
        "Messages that are not valid requests get Invalid Request",
        arguments: [
            "42",
            "\"text\"",
            "{}",
            "{\"jsonrpc\":\"1.0\",\"id\":1,\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}",
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":7}",
            "[]",
        ],
    )
    func invalidRequest(line: String) throws {
        let reply = try #require(harness.send(line: line) as? [String: Any])
        #expect(Self.error(reply).code == -32_600)
    }

    @Test("An unknown method gets Method not found")
    func unknownMethod() throws {
        let reply = try harness.request("resources/list", id: 9)
        #expect(reply["id"] as? Int == 9)
        #expect(Self.error(reply).code == -32_601)
    }

    @Test("An unknown tool gets Invalid params naming the tool")
    func unknownTool() throws {
        let reply = try harness.request("tools/call", params: ["name": "delete_meeting", "arguments": [:]])
        #expect(Self.error(reply).code == -32_602)
        #expect(Self.error(reply).message?.contains("delete_meeting") == true)
    }

    @Test("Non-object params or arguments get Invalid params")
    func badParams() throws {
        #expect(Self.error(try harness.request("tools/list", params: nil)).code == nil)
        let arrayParams = try #require(harness.send(line: #"{"jsonrpc":"2.0","id":1,"method":"ping","params":[1]}"#))
        #expect(Self.error(try #require(arrayParams as? [String: Any])).code == -32_602)
        let reply = try harness.request("tools/call", params: ["name": "list_meetings", "arguments": "all"])
        #expect(Self.error(reply).code == -32_602)
    }

    @Test("Notifications and client responses get no reply, even unknown ones")
    func noReplies() throws {
        let cancelled: [String: Any] = [
            "jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1],
        ]
        #expect(try harness.send(cancelled) == nil)
        #expect(try harness.send(["jsonrpc": "2.0", "method": "notifications/whatever"]) == nil)
        #expect(try harness.send(["jsonrpc": "2.0", "id": 5, "result": [:]]) == nil)
        #expect(harness.send(line: "   ") == nil)
    }

    @Test("A batch gets one array reply with an entry per request")
    func batch() throws {
        let line = """
        [{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},\
        {"jsonrpc":"2.0","id":2,"method":"nope"}]
        """
        let replies = try #require(harness.send(line: line) as? [[String: Any]])
        #expect(replies.count == 2)
        #expect(replies.first?["result"] != nil)
        #expect(Self.error(replies[1]).code == -32_601)
    }

    @Test("run() answers line by line until end of input, past bad lines")
    func runLoop() {
        var input = [
            "not json",
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        ]
        var output: [String] = []
        harness.server.run(
            readLine: { input.isEmpty ? nil : input.removeFirst() },
            write: { output.append($0) },
        )
        #expect(output.count == 3)
        #expect(output.allSatisfy { !$0.contains("\n") }, "one message per line")
        #expect(output[0].contains("-32700"))
        #expect(output[1].contains("\"id\":1"))
        #expect(output[2].contains("list_meetings"))
    }
}
