import Foundation
import Testing
@testable import TranscribeerMCP
import TranscribeerSessions

enum PinnedSessions {
    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // TranscribeerMCPTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // gui
        .deletingLastPathComponent() // repository root
        .appendingPathComponent("tests/e2e/sessions", isDirectory: true)
    static let current = "v0.3-two-source"
    static let python = "v0.1-python"
    static let calendarChoice = "v0.4-calendar-choice"
    static let outline = "v0.5-outline"
    static let outlineEdited = "v0.6-outline-edited"
}

/// A sessions folder in the temporary directory, removed by `remove()`.
struct TempSessions {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Copies both pinned sessions in.
    static func withPinnedSessions() throws -> Self {
        let temp = try Self()
        for name in [PinnedSessions.current, PinnedSessions.python] {
            try FileManager.default.copyItem(
                at: PinnedSessions.folder.appendingPathComponent(name),
                to: temp.root.appendingPathComponent(name),
            )
        }
        return temp
    }

    /// A session folder with `meta.json` and optional files.
    @discardableResult
    func addSession(_ id: String, meta: [String: Any], files: [String: String] = [:]) throws -> URL {
        let folder = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: meta)
        try data.write(to: folder.appendingPathComponent("meta.json"))
        for (name, text) in files {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return folder
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Drives `MCPServer` in-process: JSON in, decoded JSON out.
final class ServerHarness {
    let server: MCPServer

    init(root: URL, timeZone: TimeZone = TimeZone(identifier: "UTC") ?? .current) {
        server = MCPServer(
            tools: MeetingTools(store: SessionStore(root: root), timeZone: timeZone),
            version: "test",
        )
    }

    /// The reply to one raw line, decoded. `nil` when the server sends nothing.
    func send(line: String) -> Any? {
        server.handle(line: line).flatMap(JSONRPC.decode)
    }

    func send(_ message: [String: Any]) throws -> [String: Any]? {
        let line = try #require(JSONRPC.encodeLine(message))
        return send(line: line) as? [String: Any]
    }

    func request(
        _ method: String,
        id: Any = 1,
        params: [String: Any]? = nil,
    ) throws -> [String: Any] {
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        return try #require(try send(message))
    }

    /// `tools/call`, returning the `result` object.
    func callTool(
        _ name: String,
        _ arguments: [String: Any] = [:],
        meta: [String: Any]? = nil,
    ) throws -> [String: Any] {
        var params: [String: Any] = ["name": name, "arguments": arguments]
        if let meta { params["_meta"] = meta }
        let reply = try request("tools/call", params: params)
        return try #require(reply["result"] as? [String: Any], "no result in \(reply)")
    }

    /// The structured result of a successful tool call, read from the text
    /// block (always present) so it works for every protocol version.
    func toolJSON(_ name: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
        let result = try callTool(name, arguments)
        #expect(result["isError"] as? Bool == false, "\(result)")
        let text = try #require(Self.text(of: result))
        return try #require(JSONRPC.decode(text) as? [String: Any])
    }

    static func text(of result: [String: Any]) -> String? {
        (result["content"] as? [[String: Any]])?.first?["text"] as? String
    }

    static let modernMeta: [String: Any] = [
        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities": [String: Any](),
        "io.modelcontextprotocol/clientInfo": ["name": "test", "version": "1"],
    ]
}
