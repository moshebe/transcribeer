import Foundation
import Testing
@testable import TranscribeerApp

// MARK: - Output parser

// Real tool output is one long JSON line; it stays as printed.
// swiftlint:disable line_length
struct GeminiSubscriptionOutputTests {
    /// Real `agy --output-format json` lines (agy 1.6.7), shortened: the
    /// conversation id, the usage block and the field order are as printed.
    static let structuredLine = #"""
    {"conversation_id":"288d5eae-957c-46b4-8dc9-2d73e9a2354f","status":"SUCCESS","response":"{\"segments\":[{\"end\":5.3,\"start\":0,\"text\":\"one\"},{\"end\":9.1,\"start\":5.3,\"text\":\"two\"}]}","duration_seconds":210.825634,"num_turns":1,"structured_output":{"segments":[{"end":5.3,"start":0,"text":"one"},{"end":9.1,"start":5.3,"text":"two"}]},"json_schema":"{}","usage":{"input_tokens":57497,"output_tokens":26160,"thinking_tokens":13204,"cache_read_tokens":90744,"total_tokens":83657}}
    """#

    static let plainTextLine = #"""
    {"conversation_id":"20c10b94-b6e5-4f56-af0b-2f6bb760f0ba","status":"SUCCESS","response":"Good morning everyone. This is the weekly status meeting.\n","duration_seconds":4.9422,"num_turns":1,"usage":{"input_tokens":16278,"output_tokens":499,"thinking_tokens":422,"cache_read_tokens":11118,"total_tokens":16777}}
    """#

    static let signedOutLine = #"""
    {"conversation_id":"","status":"ERROR","response":"","error":"authentication failed or timed out","num_turns":0}
    """#

    /// What print mode prints when a blocked action ended the turn.
    static let blockedLine = #"""
    {"conversation_id":"7e8389a1-7b7b-43c7-b116-e4fba15d0b8b","status":"SUCCESS","response":"","duration_seconds":8.1,"num_turns":1}
    """#

    /// The weekly limit is used up (agy 1.6.7, exit code 3). The error text
    /// is as printed; the other fields are shortened.
    static let quotaLine = #"""
    {"conversation_id":"9b7d2d64-1a83-4c4c-9a54-0f6f3a3f2f10","status":"ERROR","response":"","error":"Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 167h31m50s.","duration_seconds":1.2,"num_turns":1,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0}}
    """#

    private func segments(_ line: String, chunkSeconds: Double = 600) throws -> [CoreSegment] {
        let envelope = try #require(GeminiSubscriptionOutput.envelope(from: line))
        return try GeminiSubscriptionOutput.segments(from: envelope, timeout: 360, chunkSeconds: chunkSeconds)
    }

    @Test("Structured output gives the segments and the conversation id")
    func structured() throws {
        let envelope = try #require(GeminiSubscriptionOutput.envelope(from: Self.structuredLine))
        #expect(envelope.conversationID == "288d5eae-957c-46b4-8dc9-2d73e9a2354f")
        #expect(envelope.turns == 1)
        let result = try segments(Self.structuredLine)
        #expect(result.map(\.text) == ["one", "two"])
        #expect(result.map(\.start) == [0, 5.3])
        #expect(result.map(\.end) == [5.3, 9.1])
    }

    @Test("A warning line before the JSON object is skipped")
    func warningFirst() throws {
        let output = "warning: Invalid permission rules found\n" + Self.structuredLine
        #expect(try segments(output).count == 2)
    }

    @Test("The response text is used when structured output is missing")
    func responseFallback() throws {
        let line = #"{"conversation_id":"x","status":"SUCCESS","response":"{\"segments\":[{\"start\":1,\"end\":2,\"text\":\"hi\"}]}","num_turns":1}"#
        #expect(try segments(line).map(\.text) == ["hi"])
    }

    @Test("Error status, prose, empty reply and extra turns are rejected", arguments: [
        (signedOutLine, GeminiSubscriptionError.notSignedIn),
        (plainTextLine, .badOutput("the reply is not segment JSON")),
        (blockedLine, .badOutput("empty reply")),
        (
            #"{"conversation_id":"x","status":"SUCCESS","response":"{\"segments\":[]}","num_turns":2}"#,
            .unexpectedTurns(2)
        ),
        (
            #"{"status":"ERROR","error":"deadline exceeded","num_turns":1}"#,
            .timedOut(seconds: 360)
        ),
        (quotaLine, .quotaReached(
            "Individual quota reached. Please upgrade your subscription to increase your limits. "
                + "Resets in 167h31m50s."
        )),
        (
            #"{"status":"ERROR","error":"INVALID_ARGUMENT (code 400): Unable to process input","num_turns":1}"#,
            .failed("INVALID_ARGUMENT (code 400): Unable to process input.")
        ),
    ])
    func rejects(line: String, expected: GeminiSubscriptionError) {
        #expect(throws: expected) { _ = try segments(line) }
    }

    @Test("Output with no JSON object has no envelope", arguments: ["", "agy: no output produced", "[1,2]"])
    func noEnvelope(output: String) {
        #expect(GeminiSubscriptionOutput.envelope(from: output) == nil)
    }

    @Test("Segments that start after the chunk or have bad times are dropped")
    func dropsBadSegments() throws {
        let line = #"""
        {"status":"SUCCESS","num_turns":1,"structured_output":{"segments":[{"start":1,"end":2,"text":"ok"},{"start":-1,"end":2,"text":"neg"},{"start":700,"end":705,"text":"late"},{"start":3,"end":2,"text":"swapped"}]}}
        """#
        let result = try segments(line, chunkSeconds: 600)
        #expect(result.map(\.text) == ["ok", "swapped"])
        #expect(result.last?.end == 3)
    }

    @Test("Only a transient error is retried")
    func transient() {
        #expect(CloudRetryPolicy.isRetryable(GeminiSubscriptionError.badOutput("x")))
        #expect(CloudRetryPolicy.isRetryable(GeminiSubscriptionError.timedOut(seconds: 1)))
        #expect(!CloudRetryPolicy.isRetryable(GeminiSubscriptionError.notSignedIn))
        #expect(!CloudRetryPolicy.isRetryable(GeminiSubscriptionError.unexpectedTurns(2)))
        #expect(!CloudRetryPolicy.isRetryable(GeminiSubscriptionError.quotaReached("x")))
    }
}

// swiftlint:enable line_length

// MARK: - Invocation

struct AntigravityCLIInvocationTests {
    private func settings(_ arguments: [String]) throws -> [String: Any] {
        let index = try #require(arguments.firstIndex(of: "--settings"))
        let data = try #require(arguments[index + 1].data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Print mode with JSON output, a schema, a time limit and no slash commands")
    func arguments() throws {
        let arguments = AntigravityCLI.arguments(
            audioPaths: ["/tmp/x/audio.m4a"], model: "gemini-test", language: "he", durationMs: 600_000, timeout: 400
        )
        #expect(arguments.first == "--print")
        #expect(arguments.contains("--disable-slash-commands"))
        #expect(arguments.contains("--sandbox"))
        #expect(arguments.joined(separator: " ").contains("--output-format json"))
        #expect(arguments.joined(separator: " ").contains("--print-timeout 400s"))
        #expect(arguments.joined(separator: " ").contains("--model gemini-test"))
        #expect(arguments.contains(AntigravityCLI.responseSchema))
        #expect(!arguments.contains("--dangerously-skip-permissions"))
    }

    @Test("Rules allow reading the chunk only and deny every action tool")
    func rules() throws {
        let settings = try settings(AntigravityCLI.arguments(
            audioPaths: ["/a/audio.m4a", "/private/a/audio.m4a"],
            model: "default",
            language: nil,
            durationMs: 1,
            timeout: 1
        ))
        // `auto` mode would allow reads outside the folder.
        #expect((settings["agentMode"] as? String)?.isEmpty == true)
        #expect(settings["allowNonWorkspaceAccess"] as? Bool == false)
        let permissions = try #require(settings["permissions"] as? [String: [String]])
        #expect(permissions["allow"] == ["read_file(/a/audio.m4a)", "read_file(/private/a/audio.m4a)"])
        #expect(permissions["ask"]?.isEmpty == true)
        for action in ["command", "write_file", "read_url", "execute_url", "download_url", "mcp"] {
            #expect(permissions["deny"]?.contains("\(action)(*)") == true, "\(action) is not denied")
        }
    }

    @Test("The default model adds no model argument", arguments: ["default", ""])
    func defaultModel(model: String) {
        let arguments = AntigravityCLI.arguments(
            audioPaths: ["/a"], model: model, language: nil, durationMs: 1, timeout: 1
        )
        #expect(!arguments.contains("--model"))
    }

    @Test("The language is a hint in the prompt; auto gives none")
    func languageHint() {
        #expect(AntigravityCLI.prompt(language: "he", durationMs: 1).contains("probably `he`"))
        #expect(!AntigravityCLI.prompt(language: nil, durationMs: 1).contains("probably"))
        #expect(AntigravityCLI.prompt(language: nil, durationMs: 1).contains("do not translate"))
        #expect(AntigravityCLI.prompt(language: nil, durationMs: 599_936).contains("from 0 to 599936"))
    }

    @Test("API-key and Google Cloud variables do not reach the tool")
    func environmentScrub() {
        let environment = [
            "GEMINI_API_KEY": "k", "GOOGLE_API_KEY": "k", "GOOGLE_GENAI_USE_VERTEXAI": "true",
            "GOOGLE_CLOUD_PROJECT": "p", "GOOGLE_APPLICATION_CREDENTIALS": "/c.json",
            "VERTEXAI_LOCATION": "us", "HOME": "/Users/x", "PATH": "/usr/bin",
        ]
        let child = AntigravityCLI.childEnvironment(from: environment)
        #expect(Set(child.keys) == ["HOME", "PATH"])
        #expect(child["PATH"]?.hasPrefix("/usr/bin:") == true)
    }

    @Test("Sign-in status: a Google account is ready, other methods are paid, no line is signed out")
    func status() {
        let google = AntigravityCLI.parseStatus("Signed in as someone@example.com (Google OAuth).\n")
        #expect(google.signedIn && !google.usesAPIKey)
        #expect(google.detail == "Google account")

        let project = AntigravityCLI.parseStatus("Signed in as someone@example.com (Cloud project).")
        #expect(project.signedIn && project.usesAPIKey)
        #expect(project.detail == "signed in with Cloud project")

        #expect(!AntigravityCLI.parseStatus("Not signed in.").signedIn)
        #expect(!AntigravityCLI.parseStatus("").signedIn)
    }

    @Test("Remaining weekly limit from agy usage --json")
    func remainingQuota() {
        // swiftlint:disable line_length
        let output = #"""
        {"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t0%\n","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.25,"reset_time":"2027-01-07T19:41:20Z"}]}]}}}
        """#
        // swiftlint:enable line_length
        #expect(AntigravityCLI.parseQuota(output) == .init(remaining: 0.25, resetsAt: "2027-01-07T19:41:20Z"))
        #expect(AntigravityCLI.parseQuota("not json") == nil)
    }

    @Test("Model list lines are id, tab, name")
    func models() {
        let output = "Fetching available models...\ngemini-helium-high\tGemini Helium (High)\n"
            + "gemini-4-hydrogen-low\tGemini Hydrogen (Low)\n\n"
        let models = AntigravityCLI.parseModels(output)
        #expect(models.map(\.id) == ["gemini-helium-high", "gemini-4-hydrogen-low"])
        #expect(models.first?.name == "Gemini Helium (High)")
    }
}

// MARK: - Runner with a stand-in tool

/// Runs the real process code against a shell script that stands in for `agy`.
struct GeminiSubscriptionRunnerTests {
    /// A stand-in tool that logs what it sees into `log`, then runs `body`.
    private struct StandIn {
        let executable: URL
        let log: URL

        func read(_ name: String) -> String {
            (try? String(contentsOf: log.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
    }

    private static func usageJSON(remaining: Double) -> String {
        #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"remaining_fraction":"#
            + "\(remaining)" + #","reset_time":"2027-01-07T19:41:20Z"}]}]}}}"#
    }

    private func standIn(_ body: String, remaining: Double = 0.5) throws -> StandIn {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-agy-\(UUID().uuidString)", isDirectory: true)
        let log = root.appendingPathComponent("log", isDirectory: true)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("agy")
        let script = """
            #!/bin/sh
            LOG='\(log.path)'
            case "$1" in
              login) echo "Signed in as someone@example.com (Google OAuth)."; exit 0 ;;
              conversations) echo "$@" >> "$LOG/cleaned"; exit 0 ;;
              usage) echo '\(Self.usageJSON(remaining: remaining))'; exit 0 ;;
            esac
            pwd -P > "$LOG/pwd"
            ls -A > "$LOG/ls"
            for a in "$@"; do printf '%s\\n' "$a"; done > "$LOG/args"
            env > "$LOG/env"
            if read -r line; then echo open > "$LOG/stdin"; else echo closed > "$LOG/stdin"; fi
            \(body)
            """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return StandIn(executable: executable, log: log)
    }

    private func audio() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chunk-\(UUID().uuidString).m4a")
        try Data("fake audio".utf8).write(to: url)
        return url
    }

    private func request(_ tool: StandIn, audio: URL) -> GeminiSubscriptionTranscription.Request {
        .init(executable: tool.executable, audioURL: audio, model: "default", language: "en", chunkSeconds: 600)
    }

    private func printLine(_ line: String) -> String {
        "cat <<'JSON'\n\(line)\nJSON"
    }

    @Test("Success: the chunk runs alone in an empty folder that is removed; the conversation is deleted")
    func success() async throws {
        let tool = try standIn(printLine(GeminiSubscriptionOutputTests.structuredLine))
        let audio = try audio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let segments = try await GeminiSubscriptionTranscription.call(request(tool, audio: audio))

        #expect(segments.map(\.text) == ["one", "two"])
        #expect(tool.read("ls") == "audio.m4a\n")
        #expect(tool.read("stdin") == "closed\n")
        let folder = tool.read("pwd").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(folder.contains("transcribeer-agy-"))
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(tool.read("args").contains("read_file(\(folder)/audio.m4a)"))
        #expect(tool.read("cleaned") == "conversations clean --yes 288d5eae-957c-46b4-8dc9-2d73e9a2354f\n")
    }

    @Test("The child gets no API-key variable")
    func childEnvironment() async throws {
        // A name of its own: other tests read the real key variables.
        let name = "GEMINI_TEST_KEY_\(UUID().uuidString.prefix(8))"
        setenv(name, "should-not-pass", 1)
        defer { unsetenv(name) }
        let tool = try standIn(printLine(GeminiSubscriptionOutputTests.structuredLine))
        let audio = try audio()
        defer { try? FileManager.default.removeItem(at: audio) }

        _ = try await GeminiSubscriptionTranscription.call(request(tool, audio: audio))

        #expect(!tool.read("env").contains(name))
    }

    @Test("Error status, prose and two turns become errors", arguments: [
        (GeminiSubscriptionOutputTests.signedOutLine, GeminiSubscriptionError.notSignedIn),
        (GeminiSubscriptionOutputTests.plainTextLine, .badOutput("the reply is not segment JSON")),
        (
            #"{"conversation_id":"x","status":"SUCCESS","structured_output":{"segments":[]},"num_turns":2}"#,
            .unexpectedTurns(2)
        ),
    ])
    func toolErrors(line: String, expected: GeminiSubscriptionError) async throws {
        let tool = try standIn(printLine(line))
        let audio = try audio()
        defer { try? FileManager.default.removeItem(at: audio) }

        await #expect(throws: expected) {
            _ = try await GeminiSubscriptionTranscription.call(request(tool, audio: audio))
        }
    }

    @Test("Output that is not JSON reports the tool's error text")
    func notJSON() async throws {
        let tool = try standIn("echo 'agy: no output produced' >&2\necho hello\nexit 1")
        let audio = try audio()
        defer { try? FileManager.default.removeItem(at: audio) }

        await #expect(throws: GeminiSubscriptionError.badOutput("no JSON reply: agy: no output produced")) {
            _ = try await GeminiSubscriptionTranscription.call(request(tool, audio: audio))
        }
    }

    @Test("Cancel stops the tool at once")
    func cancel() async throws {
        // `sleep` runs as a child that keeps the output pipe open after the
        // tool stops: the runner must not wait for that pipe to close.
        // The limit below only has to prove the cancel did not wait for the
        // 1-hour tool; a short limit fails on a busy runner.
        let tool = try standIn("echo $$ > \"$LOG/pid\"\nsleep 3600\necho late")
        let audio = try audio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let task = Task { try await GeminiSubscriptionTranscription.call(request(tool, audio: audio)) }
        var pid: Int32?
        // Under a full parallel test run the stand-in can take seconds to start.
        for _ in 0..<6_000 where pid == nil {
            try await Task.sleep(for: .milliseconds(50))
            pid = Int32(tool.read("pid").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let toolPID = try #require(pid)
        let started = Date()
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(started) < 600)
        #expect(kill(toolPID, 0) != 0, "the tool still runs")
    }

    @Test("A used-up weekly limit stops the run before any chunk; a ready tool passes")
    func quotaCheck() async throws {
        let empty = try standIn("exit 9", remaining: 0)
        let expected = GeminiSubscriptionError.quotaReached("the weekly limit is used up until 2027-01-07T19:41:20Z.")
        await #expect(throws: expected) {
            _ = try await GeminiSubscriptionTranscription.requireReady(executable: empty.executable)
        }
        let ready = try standIn("exit 9")
        let checked = try await GeminiSubscriptionTranscription.requireReady(executable: ready.executable)
        #expect(checked == ready.executable)
        #expect(ready.read("args").isEmpty, "a status check must not start a transcription")
    }

    @Test("A signed-out tool stops the run before any chunk")
    func requireReady() async throws {
        await #expect(throws: GeminiSubscriptionError.notInstalled) {
            _ = try await GeminiSubscriptionTranscription.requireReady(executable: nil)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fake-agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("agy")
        try "#!/bin/sh\necho 'Not signed in.'\nexit 1\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        await #expect(throws: GeminiSubscriptionError.notSignedIn) {
            _ = try await GeminiSubscriptionTranscription.requireReady(executable: executable)
        }
    }
}
