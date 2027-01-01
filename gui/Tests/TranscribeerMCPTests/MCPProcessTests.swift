import Foundation
import Testing

/// Starts the built `transcribeer-mcp` binary and talks to it over pipes, as
/// an AI assistant does: real stdin/stdout framing, stderr kept apart.
struct MCPProcessTests {
    /// Marker for `Bundle(for:)`: the test bundle sits in the build products
    /// folder, next to the `transcribeer-mcp` binary.
    private final class BundleMarker {}

    static var binary: URL {
        Bundle(for: BundleMarker.self).bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("transcribeer-mcp")
    }

    @Test("The binary does a real handshake and list_meetings over pipes")
    func handshakeOverPipes() throws {
        let binary = Self.binary
        try #require(
            FileManager.default.isExecutableFile(atPath: binary.path),
            "build transcribeer-mcp first: swift build --product transcribeer-mcp",
        )
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--sessions-dir", PinnedSessions.folder.path]
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        let requests = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","#
                + #""capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_meetings","arguments":{}}}"#,
        ]
        stdin.fileHandleForWriting.write(Data((requests.joined(separator: "\n") + "\n").utf8))
        // End of input is the stdio shutdown signal: the server must exit.
        try stdin.fileHandleForWriting.close()

        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let lines = (String(bytes: output, encoding: .utf8) ?? "").split(separator: "\n").map(String.init)
        #expect(lines.count == 2, "one reply per request, nothing else on stdout: \(lines)")
        let replies = try lines.map { line in
            try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        let initialize = try #require(replies.first?["result"] as? [String: Any])
        #expect(initialize["protocolVersion"] as? String == "2025-06-18")

        let list = try #require(replies.last?["result"] as? [String: Any])
        let structured = try #require(list["structuredContent"] as? [String: Any])
        let ids = (structured["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        #expect(Set(ids ?? []) == [
            "v0.3-two-source", "v0.1-python", "v0.4-tags", "v0.4-speakers", PinnedSessions.calendarChoice,
            PinnedSessions.outline, PinnedSessions.outlineEdited,
        ])

        #expect((String(bytes: errors, encoding: .utf8) ?? "").contains("transcribeer-mcp:"), "logs go to stderr")
    }

    @Test("The binary answers the new lookup arguments over pipes: match all, a transcript range, people and tags")
    func lookupOverPipes() throws {
        let binary = Self.binary
        try #require(FileManager.default.isExecutableFile(atPath: binary.path))
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--sessions-dir", PinnedSessions.folder.path]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()

        let requests = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","#
                + #""capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_meetings","#
                + #""arguments":{"query":"friday budget","match":"all"}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_meeting","#
                + #""arguments":{"id":"v0.3-two-source","transcript_from":"100:05"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_meetings","#
                + #""arguments":{"people":["noa"],"tags":["1:1"]}}}"#,
        ]
        stdin.fileHandleForWriting.write(Data((requests.joined(separator: "\n") + "\n").utf8))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let replies = try (String(bytes: output, encoding: .utf8) ?? "").split(separator: "\n").map { line in
            try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        try #require(replies.count == 4)
        func structured(_ reply: [String: Any]) -> [String: Any]? {
            (reply["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        }
        let search = try #require(structured(replies[1]))
        let meeting = (search["meetings"] as? [[String: Any]])?.first
        #expect(meeting?["id"] as? String == "v0.3-two-source")
        #expect(meeting?["matched_words"] as? [String] == ["friday", "budget"])
        let transcript = try #require(structured(replies[2])?["transcript"] as? [String: Any])
        #expect(transcript["text"] as? String == "[100:05] Them: Please send it to me before Friday.")
        let filtered = try #require(structured(replies[3])?["meetings"] as? [[String: Any]])
        #expect(filtered.map { $0["id"] as? String } == ["v0.4-tags"])
        let people = filtered.first?["people"] as? [[String: Any]]
        #expect(people?.map { $0["from"] as? String } == ["seen", "seen"])
    }
}
