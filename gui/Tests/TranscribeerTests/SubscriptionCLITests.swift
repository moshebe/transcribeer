import Foundation
import Testing
@testable import TranscribeerApp

struct SubscriptionCLIOutputParserTests {
    private func events(_ tool: SubscriptionCLI, _ lines: [String]) -> [SubscriptionCLIOutputParser.Event] {
        var parser = SubscriptionCLIOutputParser(tool: tool)
        return lines.flatMap { parser.parse(line: $0) }
    }

    // Lines in the shape Claude Code 2.1 prints with
    // `--print --output-format stream-json --verbose --include-partial-messages`.
    private static let claudeDelta1 = #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"#
        + #""delta":{"type":"text_delta","text":"The team"}},"session_id":"s"}"#
    private static let claudeDelta2 = #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"#
        + #""delta":{"type":"text_delta","text":" ships Monday."}},"session_id":"s"}"#
    private static let claudeThinking = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"#
        + #""delta":{"type":"thinking_delta","thinking":""}},"session_id":"s"}"#
    private static let claudeResult = #"{"type":"result","subtype":"success","is_error":false,"#
        + #""result":"The team ships Monday.","usage":{"input_tokens":2,"cache_creation_input_tokens":631,"#
        + #""cache_read_input_tokens":10,"output_tokens":107}}"#

    @Test("Claude Code: text deltas, then usage")
    func claudeStream() {
        let result = events(.claude, [
            #"{"type":"system","subtype":"init","tools":[]}"#,
            Self.claudeThinking,
            Self.claudeDelta1,
            Self.claudeDelta2,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"The team ships Monday."}]}}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}"#,
            Self.claudeResult,
        ])

        #expect(result == [
            .text("The team"),
            .text(" ships Monday."),
            .completed(TokenUsage(inputTokens: 643, outputTokens: 107)),
        ])
    }

    @Test("Claude Code: with no partial messages the result line gives the text once")
    func claudeResultOnly() {
        #expect(events(.claude, [Self.claudeResult]) == [
            .text("The team ships Monday."),
            .completed(TokenUsage(inputTokens: 643, outputTokens: 107)),
        ])
    }

    @Test("Claude Code: an error result is a failure, not text")
    func claudeFailure() {
        let line = #"{"type":"result","subtype":"success","is_error":true,"#
            + #""result":"Not logged in · Please run /login"}"#

        #expect(events(.claude, [line]) == [.failure("Not logged in · Please run /login")])
    }

    @Test("Codex: whole messages, then usage")
    func codexStream() {
        let result = events(.codex, [
            #"{"type":"thread.started","thread_id":"t"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.completed","item":{"id":"item_0","type":"reasoning","text":"thinking"}}"#,
            #"{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"First part."}}"#,
            #"{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"Second part."}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":900,"cached_input_tokens":0,"output_tokens":40}}"#,
        ])

        #expect(result == [
            .text("First part."),
            .text("\n\nSecond part."),
            .completed(TokenUsage(inputTokens: 900, outputTokens: 40)),
        ])
    }

    // These two lines are what codex-cli 0.174 prints for an expired sign-in.
    @Test("Codex: an expired sign-in is a failure")
    func codexFailure() {
        let message = "Your access token could not be refreshed because your refresh token has expired. "
            + "Please log out and sign in again."
        let result = events(.codex, [
            #"{"type":"error","message":"\#(message)"}"#,
            #"{"type":"turn.failed","error":{"message":"\#(message)"}}"#,
        ])

        #expect(result == [.failure(message), .failure(message)])
    }

    @Test("Lines that are not JSON give no event", arguments: SubscriptionCLI.allCases)
    func ignoresNoise(tool: SubscriptionCLI) {
        #expect(events(tool, ["", "warning: something", "{not json", #"{"no_type":1}"#]).isEmpty)
    }
}

struct SubscriptionCLIInvocationTests {
    @Test("Claude Code runs with no tools, no user settings and no saved session")
    func claudeArguments() {
        let arguments = SubscriptionCLI.claude.arguments(systemPrompt: "Summarize.", model: "sonnet")

        #expect(arguments == [
            "--print",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--system-prompt", "Summarize.",
            "--tools", "",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--no-session-persistence",
            "--model", "sonnet",
        ])
    }

    @Test("Codex runs read-only, with no user configuration, and reads standard input")
    func codexArguments() {
        let arguments = SubscriptionCLI.codex.arguments(systemPrompt: "Summarize.", model: "gpt-x")

        #expect(arguments == [
            "exec", "--json", "--skip-git-repo-check", "--ephemeral",
            "--ignore-user-config", "--ignore-rules",
            "--sandbox", "read-only",
            "--model", "gpt-x",
            "-",
        ])
    }

    @Test("The default model adds no model argument", arguments: SubscriptionCLI.allCases, ["default", ""])
    func defaultModel(tool: SubscriptionCLI, model: String) {
        #expect(tool.arguments(systemPrompt: "p", model: model).contains("--model") == false)
    }

    @Test("Codex gets the instructions in its one message; Claude Code gets the transcript only")
    func standardInput() {
        #expect(SubscriptionCLI.claude.standardInput(systemPrompt: "PROMPT", userMessage: "TEXT") == "TEXT")
        let codex = SubscriptionCLI.codex.standardInput(systemPrompt: "PROMPT", userMessage: "TEXT")
        #expect(codex.hasPrefix("PROMPT\n"))
        #expect(codex.hasSuffix("\nTEXT"))
    }

    @Test("The child process gets no variable that would bill an API key")
    func scrubsBillingVariables() {
        let environment = [
            "ANTHROPIC_API_KEY": "sk-ant", "ANTHROPIC_AUTH_TOKEN": "t", "CLAUDE_CODE_USE_BEDROCK": "1",
            "OPENAI_API_KEY": "sk", "CODEX_API_KEY": "sk", "HOME": "/Users/u", "PATH": "/custom/bin",
        ]

        let claude = SubscriptionCLI.claude.childEnvironment(from: environment)
        #expect(claude["ANTHROPIC_API_KEY"] == nil)
        #expect(claude["ANTHROPIC_AUTH_TOKEN"] == nil)
        #expect(claude["CLAUDE_CODE_USE_BEDROCK"] == nil)
        #expect(claude["HOME"] == "/Users/u")
        #expect(claude["PATH"]?.hasSuffix(":/custom/bin") == true)
        #expect(claude["PATH"]?.contains("/opt/homebrew/bin") == true)

        let codex = SubscriptionCLI.codex.childEnvironment(from: environment)
        #expect(codex["OPENAI_API_KEY"] == nil)
        #expect(codex["CODEX_API_KEY"] == nil)
    }

    @Test("Finds the tool in a known folder first, then on PATH")
    func locate() {
        let onPath = SubscriptionCLI.claude.locate(environment: ["PATH": "/a:/b"]) { $0 == "/b/claude" }
        #expect(onPath?.path == "/b/claude")

        let known = SubscriptionCLI.codex.locate(environment: ["PATH": "/b"]) { path in
            path == "/opt/homebrew/bin/codex" || path == "/b/codex"
        }
        #expect(known?.path == "/opt/homebrew/bin/codex")

        #expect(SubscriptionCLI.claude.locate(environment: [:]) { _ in false } == nil)
    }
}

struct SubscriptionCLIStatusTests {
    @Test("Claude Code signed in with a subscription is ready")
    func claudeSubscription() {
        let output = #"{"loggedIn": true, "authMethod": "claude.ai", "subscriptionType": "max"}"#

        let status = SubscriptionCLI.parseStatus(.claude, output: output)

        #expect(status.signedIn)
        #expect(status.usesAPIKey == false)
        #expect(status.detail == "Claude subscription (max)")
    }

    @Test("Claude Code signed in with an API key is flagged")
    func claudeAPIKey() {
        let status = SubscriptionCLI.parseStatus(.claude, output: #"{"loggedIn": true, "authMethod": "api_key"}"#)

        #expect(status.signedIn)
        #expect(status.usesAPIKey)
    }

    @Test("Signed out or unreadable output is not signed in", arguments: [
        (SubscriptionCLI.claude, #"{"loggedIn": false}"#),
        (SubscriptionCLI.claude, ""),
        (SubscriptionCLI.codex, "Not logged in"),
        (SubscriptionCLI.codex, ""),
    ])
    func signedOut(tool: SubscriptionCLI, output: String) {
        #expect(SubscriptionCLI.parseStatus(tool, output: output).signedIn == false)
    }

    @Test("Codex: ChatGPT sign-in is the subscription, an API key is flagged")
    func codex() {
        let chatGPT = SubscriptionCLI.parseStatus(.codex, output: "Logged in using ChatGPT\n")
        #expect(chatGPT.signedIn)
        #expect(chatGPT.usesAPIKey == false)

        let apiKey = SubscriptionCLI.parseStatus(.codex, output: "Logged in using an API key - sk-***\n")
        #expect(apiKey.signedIn)
        #expect(apiKey.usesAPIKey)
    }

    @Test("Ready needs the tool, a sign-in and no API key")
    func isReady() {
        let tool = URL(fileURLWithPath: "/opt/homebrew/bin/claude")
        #expect(SubscriptionCLI.Status(executable: tool, signedIn: true, detail: nil, usesAPIKey: false).isReady)
        #expect(!SubscriptionCLI.Status(executable: nil, signedIn: true, detail: nil, usesAPIKey: false).isReady)
        #expect(!SubscriptionCLI.Status(executable: tool, signedIn: false, detail: nil, usesAPIKey: false).isReady)
        #expect(!SubscriptionCLI.Status(executable: tool, signedIn: true, detail: nil, usesAPIKey: true).isReady)
    }
}

/// Runs the real process code against a shell script that stands in for the tool.
struct SubscriptionCLIRunnerTests {
    private func script(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-cli-\(UUID().uuidString).sh")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func collect(
        _ tool: SubscriptionCLI,
        executable: URL,
        userMessage: String = "transcript"
    ) async throws -> (text: String, usage: TokenUsage?) {
        let stream = try SubscriptionCLIRunner.stream(
            tool,
            executable: executable,
            systemPrompt: "prompt",
            userMessage: userMessage,
            model: "default"
        )
        var text = ""
        var usage: TokenUsage?
        for try await event in stream {
            switch event {
            case let .textDelta(fragment): text += fragment
            case let .completed(reported): usage = reported
            }
        }
        return (text, usage)
    }

    @Test("Streams the reply and the usage; the tool receives the whole transcript")
    func streamsReply() async throws {
        // The stand-in counts the bytes it reads, so a transcript larger than
        // a pipe buffer proves the writer and the reader do not block each other.
        let executable = try script(#"""
        bytes=$(wc -c | tr -d ' ')
        printf '{"type":"item.completed","item":{"type":"agent_message","text":"read %s bytes"}}\n' "$bytes"
        printf '{"type":"turn.completed","usage":{"input_tokens":7,"output_tokens":3}}\n'
        """#)
        defer { try? FileManager.default.removeItem(at: executable) }
        let transcript = String(repeating: "x", count: 300_000)
        let expected = SubscriptionCLI.codex.standardInput(systemPrompt: "prompt", userMessage: transcript).utf8.count

        let result = try await collect(.codex, executable: executable, userMessage: transcript)

        #expect(result.text == "read \(expected) bytes")
        #expect(result.usage == TokenUsage(inputTokens: 7, outputTokens: 3))
    }

    @Test("A failure the tool reports becomes the error")
    func reportsToolFailure() async throws {
        let executable = try script(#"""
        cat > /dev/null
        printf '{"type":"result","is_error":true,"result":"Not logged in"}\n'
        exit 1
        """#)
        defer { try? FileManager.default.removeItem(at: executable) }

        await #expect(throws: SubscriptionCLIError.failed(.claude, "Not logged in")) {
            _ = try await collect(.claude, executable: executable)
        }
    }

    @Test("A crash with no output reports the tool's error text")
    func reportsCrash() async throws {
        let executable = try script(#"""
        cat > /dev/null
        echo "boom" >&2
        exit 3
        """#)
        defer { try? FileManager.default.removeItem(at: executable) }

        await #expect(throws: SubscriptionCLIError.failed(.claude, "boom")) {
            _ = try await collect(.claude, executable: executable)
        }
    }

    @Test("A run with no text is an empty reply")
    func emptyReply() async throws {
        let executable = try script("cat > /dev/null")
        defer { try? FileManager.default.removeItem(at: executable) }

        await #expect(throws: SubscriptionCLIError.emptyReply(.codex)) {
            _ = try await collect(.codex, executable: executable)
        }
    }
}
