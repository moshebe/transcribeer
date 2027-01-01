import Foundation
import Testing
@testable import TranscribeerApp

// Real tool output is one long JSON line; it stays as printed.
// swiftlint:disable line_length

/// Lines printed by `cursor-agent -p --output-format stream-json
/// --stream-partial-output` (version 2026.12.15), shortened to three deltas.
enum CursorLines {
    static let initLogin = #"{"type":"system","subtype":"init","apiKeySource":"login","cwd":"/private/tmp/cursor-probe","session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0","model":"GPT-6.2 Sol 272K High","permissionMode":"default"}"#
    static let user = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Summarize the meeting transcript."}]},"session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0"}"#
    static let deltas = [
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Please"}]},"session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0","timestamp_ms":1798746585186}"#,
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":" provide"}]},"session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0","timestamp_ms":1798746585188}"#,
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":" it."}]},"session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0","timestamp_ms":1798746585191}"#,
    ]
    static let wholeMessage = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Please provide it."}]},"session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0"}"#
    static let result = #"{"type":"result","subtype":"success","duration_ms":3709,"duration_api_ms":3709,"is_error":false,"result":"Please provide it.","session_id":"14751cdc-42a3-44a7-a2e1-2c975b8557d0","request_id":"ff48661f-c009-4270-a03e-d3a3a6aafc3f","usage":{"inputTokens":3,"outputTokens":106,"cacheReadTokens":0,"cacheWriteTokens":17245,"reasoningTokens":86}}"#
    static let initAPIKey = #"{"type":"system","subtype":"init","apiKeySource":"env","cwd":"/private/tmp/x","session_id":"s","model":"m","permissionMode":"default"}"#
    static let errorResult = #"{"type":"result","subtype":"error","is_error":true,"result":"You've hit your usage limit","session_id":"s"}"#
}

// swiftlint:enable line_length

struct CursorOutputParserTests {
    private func events(_ lines: [String]) -> [SubscriptionCLIOutputParser.Event] {
        var parser = SubscriptionCLIOutputParser(tool: .cursor)
        return lines.flatMap { parser.parse(line: $0) } + parser.finish()
    }

    @Test("Deltas stream once; the whole message that follows is not added again")
    func streamsDeltas() {
        let lines = [CursorLines.initLogin, CursorLines.user] + CursorLines.deltas
            + [CursorLines.wholeMessage, CursorLines.result]
        #expect(events(lines) == [
            .text("Please"), .text(" provide"), .text(" it."),
            .completed(TokenUsage(inputTokens: 3 + 0 + 17245, outputTokens: 106)),
        ])
    }

    @Test("Without deltas the whole message is the reply")
    func wholeMessageOnly() {
        #expect(events([CursorLines.initLogin, CursorLines.wholeMessage, CursorLines.result]).first
            == .text("Please provide it."))
        #expect(events([CursorLines.initLogin, CursorLines.result]).first == .text("Please provide it."))
    }

    @Test("A key source other than the sign-in stops the run")
    func refusesAPIKey() {
        #expect(events([CursorLines.initAPIKey]) == [.refuse("signed in with an API key")])
        #expect(events([CursorLines.initLogin]).isEmpty)
    }

    @Test("An error result is a failure, not text")
    func errorResult() {
        #expect(events([CursorLines.initLogin, CursorLines.errorResult]) == [.failure("You've hit your usage limit")])
    }
}

struct CursorInvocationTests {
    @Test("Ask mode, sandbox, stream JSON; the message is the last argument after --")
    func arguments() {
        let arguments = SubscriptionCLI.cursor.arguments(systemPrompt: "PROMPT", model: "gpt-x", userMessage: "TEXT")
        #expect(arguments.first == "--print")
        let joined = arguments.joined(separator: " ")
        #expect(joined.contains("--mode ask"))
        #expect(joined.contains("--sandbox enabled"))
        #expect(joined.contains("--output-format stream-json --stream-partial-output"))
        #expect(joined.contains("--model gpt-x"))
        #expect(arguments.dropLast().last == "--")
        let message = arguments.last ?? ""
        #expect(message.hasPrefix("PROMPT"))
        #expect(message.hasSuffix("TEXT"))
        for flag in ["--force", "--yolo", "--approve-mcps", "--api-key", "--auto-review"] {
            #expect(!arguments.contains(flag), "\(flag) must not be passed")
        }
        #expect(!SubscriptionCLI.cursor.readsStandardInput)
    }

    @Test("The rules file denies shell, reads, writes, deletes, MCP and web fetch")
    func rules() throws {
        let rules = try #require(SubscriptionCLI.cursor.workspaceFiles[".cursor/cli.json"])
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(rules.utf8)) as? [String: [String: [String]]]
        )
        let deny = Set(object["permissions"]?["deny"] ?? [])
        #expect(deny == ["Shell(*)", "Read(**)", "Write(**)", "Delete(**)", "Mcp(*:*)", "WebFetch(*)"])
        #expect(object["permissions"]?["allow"]?.isEmpty == true)
        #expect(SubscriptionCLI.claude.workspaceFiles.isEmpty)
    }

    @Test("Cursor API keys and endpoint do not reach the tool")
    func environment() {
        let child = SubscriptionCLI.cursor.childEnvironment(from: [
            "CURSOR_API_KEY": "k", "CURSOR_API_KEY_FILE": "/k", "CURSOR_API_ENDPOINT": "https://x",
            "GROK_BUILD_API_KEY": "k", "HOME": "/Users/x",
        ])
        #expect(Set(child.keys) == ["HOME", "PATH"])
    }

    @Test("The tool is found in ~/.local/bin")
    func locate() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let found = SubscriptionCLI.cursor.locate(environment: ["PATH": "/usr/bin"]) { path in
            path == "\(home)/.local/bin/cursor-agent"
        }
        #expect(found?.path == "\(home)/.local/bin/cursor-agent")
    }

    @Test("Status: signed in, API key, signed out")
    func status() {
        let signedIn = SubscriptionCLI.parseStatus(.cursor, output: "✓ Logged in as someone@example.com\nTeam: X\n")
        #expect(signedIn.signedIn && !signedIn.usesAPIKey)
        #expect(signedIn.detail == "Cursor sign-in")
        let key = SubscriptionCLI.parseStatus(.cursor, output: "Logged in with API key")
        #expect(key.signedIn && key.usesAPIKey)
        #expect(!SubscriptionCLI.parseStatus(.cursor, output: "Not logged in").signedIn)
    }

    @Test("Model list: ids before ' - ', no auto, zero-width spaces removed")
    func models() {
        let output = "Available models\n\nauto - Auto (default)\ngpt-5.2 - GPT-5.2\n"
            + "grok-4.7-low-fast - Grok 4.7 Low Fast\u{200B}\u{200B}\n"
        #expect(SubscriptionCLI.parseCursorModels(output) == ["gpt-5.2", "grok-4.7-low-fast"])
    }
}

/// Runs the real process code against a shell script that stands in for `cursor-agent`.
struct CursorRunnerTests {
    private func script(_ body: String) throws -> (executable: URL, log: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-cursor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("cursor-agent")
        let log = root.appendingPathComponent("log.txt")
        let text = """
            #!/bin/sh
            LOG='\(log.path)'
            for last; do :; done
            printf 'args=%s\\n' "$#" > "$LOG"
            printf 'bytes=%s\\n' "$(printf '%s' "$last" | wc -c | tr -d ' ')" >> "$LOG"
            if [ -f .cursor/cli.json ]; then echo rules=yes >> "$LOG"; fi
            if read -r line; then echo stdin=open >> "$LOG"; else echo stdin=closed >> "$LOG"; fi
            \(body)
            """
        try text.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, log)
    }

    private func collect(executable: URL, transcript: String) async throws -> String {
        let stream = try SubscriptionCLIRunner.stream(
            .cursor, executable: executable, systemPrompt: "prompt", userMessage: transcript, model: "default"
        )
        var text = ""
        for try await event in stream {
            if case let .textDelta(fragment) = event { text += fragment }
        }
        return text
    }

    private func printing(_ lines: [String]) -> String {
        lines.map { "cat <<'JSON'\n\($0)\nJSON" }.joined(separator: "\n")
    }

    @Test("A 300 KB transcript goes whole as the last argument; standard input is closed; the rules are in place")
    func success() async throws {
        let tool = try script(printing([CursorLines.initLogin] + CursorLines.deltas
            + [CursorLines.wholeMessage, CursorLines.result]))
        let transcript = String(repeating: "x", count: 300_000)
        let expected = SubscriptionCLI.cursor.standardInput(systemPrompt: "prompt", userMessage: transcript).utf8.count

        let text = try await collect(executable: tool.executable, transcript: transcript)

        #expect(text == "Please provide it.")
        let log = try String(contentsOf: tool.log, encoding: .utf8)
        #expect(log.contains("bytes=\(expected)\n"))
        #expect(log.contains("rules=yes"))
        #expect(log.contains("stdin=closed"))
    }

    @Test("An API-key run is stopped at its first line")
    func refusesAPIKey() async throws {
        // The limit only has to prove the run did not wait for the 1-hour tool.
        let tool = try script(printing([CursorLines.initAPIKey]) + "\nexec sleep 3600")
        let started = Date()
        await #expect(throws: SubscriptionCLIError.paidSignIn(.cursor, "signed in with an API key")) {
            _ = try await collect(executable: tool.executable, transcript: "t")
        }
        #expect(Date().timeIntervalSince(started) < 600)
    }

    @Test("An error result becomes the error")
    func errorResult() async throws {
        let tool = try script(printing([CursorLines.initLogin, CursorLines.errorResult]) + "\nexit 1")
        await #expect(throws: SubscriptionCLIError.failed(.cursor, "You've hit your usage limit")) {
            _ = try await collect(executable: tool.executable, transcript: "t")
        }
    }

    @Test("A transcript over the argument limit fails before the tool starts")
    func tooLong() async throws {
        let tool = try script("exit 0")
        let transcript = String(repeating: "x", count: SubscriptionCLI.maxArgumentMessageBytes + 1)
        await #expect(throws: SubscriptionCLIError.tooLong(.cursor)) {
            _ = try await collect(executable: tool.executable, transcript: transcript)
        }
        #expect(!FileManager.default.fileExists(atPath: tool.log.path))
    }
}
