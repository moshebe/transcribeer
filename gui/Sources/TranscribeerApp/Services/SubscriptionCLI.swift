import Foundation

/// A coding-agent command-line tool the user has signed in to with a paid
/// subscription (Claude Code with a Claude plan, Codex with a ChatGPT plan,
/// Cursor Agent with a Cursor plan).
///
/// The app runs the tool in its non-interactive mode for a summary. The tool
/// does the sign-in and the request itself, so the app stores no credential
/// and the usage counts against the subscription, not against an API key.
enum SubscriptionCLI: String, CaseIterable, Sendable {
    case claude
    case codex
    case cursor

    var executableName: String {
        switch self {
        case .claude, .codex: rawValue
        case .cursor: "cursor-agent"
        }
    }

    var productName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        }
    }

    /// The command the user runs in Terminal to sign in.
    var loginCommand: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        case .cursor: "cursor-agent login"
        }
    }

    var installHint: String {
        switch self {
        case .claude: "Install Claude Code: brew install --cask claude-code"
        case .codex: "Install Codex: brew install codex"
        case .cursor: "Install the Cursor CLI: curl https://cursor.com/install -fsS | bash"
        }
    }

    // MARK: - Locate

    /// Folders searched after `PATH`: an app started from Finder or launchd
    /// does not always have the shell's `PATH`. `PATH` goes first, so the app
    /// runs the same install as the user's shell.
    static var candidateFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.claude/local",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
        ]
    }

    func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> URL? {
        Self.locate(executableName, environment: environment, isExecutable: isExecutable)
    }

    /// Find `name` in `PATH`, then in `candidateFolders`.
    static func locate(
        _ name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> URL? {
        let pathFolders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (pathFolders + candidateFolders)
            .map { "\($0)/\(name)" }
            .first(where: isExecutable)
            .map { URL(fileURLWithPath: $0) }
    }

    // MARK: - Invocation

    /// Name prefixes of variables that make the tool bill an API key, another
    /// cloud account or a gateway instead of the subscription. The child
    /// process does not get them. Prefixes, not names: each tool adds new
    /// provider variables over time, and the app copies the login shell's
    /// variables, so a `.zshrc` export reaches this point.
    var billingVariablePrefixes: [String] {
        switch self {
        case .claude:
            ["ANTHROPIC_", "CLAUDE_CODE_USE_", "CLAUDE_CODE_API_KEY", "AWS_BEARER_TOKEN_BEDROCK"]
        case .codex:
            ["OPENAI_", "CODEX_API_KEY"]
        case .cursor:
            // CURSOR_API_KEY, CURSOR_API_KEY_FILE and CURSOR_API_ENDPOINT.
            ["CURSOR_API_", "GROK_BUILD_API_KEY"]
        }
    }

    func childEnvironment(from environment: [String: String]) -> [String: String] {
        Self.childEnvironment(from: environment, removing: billingVariablePrefixes)
    }

    /// `environment` without the variables whose names start with one of
    /// `prefixes`, and with `candidateFolders` added to `PATH`.
    static func childEnvironment(
        from environment: [String: String],
        removing prefixes: [String]
    ) -> [String: String] {
        var child = environment.filter { variable in
            !prefixes.contains { variable.key.hasPrefix($0) }
        }
        // The tool starts helper programs (node, git); keep the usual folders reachable.
        let path = child["PATH"] ?? "/usr/bin:/bin"
        child["PATH"] = ([path] + candidateFolders).joined(separator: ":")
        return child
    }

    /// Codex features that give the model a tool. A transcript is untrusted
    /// text: with a shell, one sentence in a meeting could make the tool read
    /// a private file into the summary. `--sandbox read-only` stops writes and
    /// the network for commands, but not reads, so the tools are turned off.
    /// An unknown name makes Codex stop with an error, which is the safe side.
    static let codexToolFeatures = [
        "shell_tool", "unified_exec", "apps", "plugins", "browser_use", "computer_use",
        "multi_agent", "hooks", "image_generation", "view_image",
    ]

    /// `default` (or an empty name) lets the tool select its own model.
    static let defaultModelName = "default"

    /// Rules for Cursor Agent, written to `.cursor/cli.json` in the tool's
    /// empty working folder (the project rules). `--mode ask` is not read-only:
    /// a test run in ask mode read a file outside the folder and ran a shell
    /// command. With these rules both were denied, and so were writes, MCP
    /// tools and web fetches. The transcript is an argument, so the turn
    /// needs no tool at all.
    static let cursorRules = """
        {"permissions":{"allow":[],"deny":["Shell(*)","Read(**)","Write(**)","Delete(**)","Mcp(*:*)",\
        "WebFetch(*)"]}}
        """

    /// Files the tool needs in its working folder, by path in that folder.
    var workspaceFiles: [String: String] {
        switch self {
        case .claude, .codex: [:]
        case .cursor: [".cursor/cli.json": Self.cursorRules]
        }
    }

    /// `false` when the tool takes the message as an argument: Cursor Agent
    /// does not read standard input in print mode.
    var readsStandardInput: Bool { self != .cursor }

    /// Longest message Cursor Agent accepts as an argument. macOS allows
    /// 1 MB for all arguments and the environment together.
    static let maxArgumentMessageBytes = 800_000

    /// A run that prints nothing for this long is stopped. Claude Code and
    /// Cursor Agent print while they write. Codex prints its text at the end,
    /// so a long meeting can be silent for minutes.
    var idleTimeout: TimeInterval {
        switch self {
        case .claude, .cursor: 300
        case .codex: 900
        }
    }

    /// Arguments for one summary. Claude Code and Codex read the transcript
    /// from standard input; Cursor Agent gets it as the last argument.
    ///
    /// Both tools run with their tools turned off, save no session, and
    /// ignore the user's own agent configuration: a summary must not depend
    /// on hooks, MCP servers or instructions set up for coding, and the
    /// transcript must not be able to make the tool act.
    func arguments(systemPrompt: String, model: String, userMessage: String = "") -> [String] {
        let usesDefaultModel = model.isEmpty || model == Self.defaultModelName
        switch self {
        case .claude:
            var arguments = [
                "--print",
                "--output-format", "stream-json",
                "--verbose",
                "--include-partial-messages",
                "--system-prompt", systemPrompt,
                "--tools", "",
                "--disable-slash-commands",
                "--setting-sources", "",
                "--strict-mcp-config",
                "--no-session-persistence",
            ]
            if !usesDefaultModel { arguments += ["--model", model] }
            return arguments
        case .codex:
            var arguments = [
                "exec",
                "--json",
                "--skip-git-repo-check",
                "--ephemeral",
                "--ignore-user-config",
                "--ignore-rules",
                "--sandbox", "read-only",
                "--config", "web_search=\"disabled\"",
                "--config", "mcp_servers={}",
            ]
            arguments += Self.codexToolFeatures.flatMap { ["--disable", $0] }
            if !usesDefaultModel { arguments += ["--model", model] }
            // `-` reads the prompt from standard input.
            return arguments + ["-"]
        case .cursor:
            // No `--force`, `--approve-mcps` or `--api-key`. `--trust` only
            // skips the trust question for the empty working folder.
            var arguments = [
                "--print",
                "--mode", "ask",
                "--trust",
                "--sandbox", "enabled",
                "--output-format", "stream-json",
                "--stream-partial-output",
            ]
            if !usesDefaultModel { arguments += ["--model", model] }
            // `--` ends the options: a message that starts with `-` stays the message.
            return arguments + ["--", standardInput(systemPrompt: systemPrompt, userMessage: userMessage)]
        }
    }

    /// The text written to the tool's standard input (for Cursor Agent: its
    /// message argument).
    ///
    /// Claude Code takes the system prompt as an argument. Codex and Cursor
    /// Agent have no such argument, so the instructions go first in the one
    /// message they read.
    func standardInput(systemPrompt: String, userMessage: String) -> String {
        switch self {
        case .claude:
            userMessage
        case .codex, .cursor:
            """
            \(systemPrompt)

            Reply with the requested text only. Do not run commands and do not read files.

            \(userMessage)
            """
        }
    }

    // MARK: - Sign-in status

    struct Status: Equatable, Sendable {
        var executable: URL?
        var signedIn: Bool
        /// How the tool is signed in, for example `Claude subscription (team)`.
        var detail: String?
        /// `true` when the tool is signed in with an API key: summaries would
        /// then cost money for each request.
        var usesAPIKey: Bool

        var isReady: Bool { executable != nil && signedIn && !usesAPIKey }
    }

    func status() async -> Status {
        guard let executable = locate() else {
            return Status(executable: nil, signedIn: false, detail: nil, usesAPIKey: false)
        }
        return await status(executable: executable)
    }

    func status(executable: URL) async -> Status {
        let arguments = switch self {
        case .claude: ["auth", "status"]
        case .codex: ["login", "status"]
        case .cursor: ["status"]
        }
        let result = await SubscriptionCLIRunner.capture(self, executable: executable, arguments: arguments)
        // Claude Code prints JSON on standard output; a warning on standard
        // error must not break it. Codex prints its answer on standard error.
        let text = self == .claude ? result.output : result.output + "\n" + result.errors
        var status = Self.parseStatus(self, output: text)
        status.executable = executable
        return status
    }

    /// Read the output of `claude auth status` (JSON) or `codex login status` (one line).
    static func parseStatus(_ tool: Self, output: String) -> Status {
        switch tool {
        case .claude:
            guard
                let data = output.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                object["loggedIn"] as? Bool == true
            else {
                return Status(executable: nil, signedIn: false, detail: nil, usesAPIKey: false)
            }
            let method = object["authMethod"] as? String ?? ""
            let plan = object["subscriptionType"] as? String
            // An older version does not print the provider.
            let provider = object["apiProvider"] as? String ?? "firstParty"
            let isSubscription = method == "claude.ai" && provider == "firstParty"
            let paidMethod = provider == "firstParty" ? method : provider
            let detail = isSubscription
                ? "Claude subscription" + (plan.map { " (\($0))" } ?? "")
                : "signed in with \(paidMethod.isEmpty ? "an API key" : paidMethod)"
            return Status(executable: nil, signedIn: true, detail: detail, usesAPIKey: !isSubscription)
        case .codex:
            // The line can follow warnings, so search every line.
            let lines = output.lowercased().split(whereSeparator: \.isNewline)
            guard let lowered = lines.first(where: { $0.hasPrefix("logged in") }) else {
                return Status(executable: nil, signedIn: false, detail: nil, usesAPIKey: false)
            }
            let usesAPIKey = lowered.contains("api key")
            // Codex prints this for an expired sign-in too; only a run shows that.
            let detail = usesAPIKey ? "signed in with an API key" : "ChatGPT sign-in (checked at the next summary)"
            return Status(executable: nil, signedIn: true, detail: detail, usesAPIKey: usesAPIKey)
        case .cursor:
            // `✓ Logged in as <account>`; the account name is personal data and is not kept.
            let lines = output.lowercased().split(whereSeparator: \.isNewline)
            guard let lowered = lines.first(where: { $0.contains("logged in") && !$0.contains("not logged in") }) else {
                return Status(executable: nil, signedIn: false, detail: nil, usesAPIKey: false)
            }
            let usesAPIKey = lowered.contains("api key")
            // A run checks the key source again (`apiKeySource` in its first line).
            let detail = usesAPIKey ? "signed in with an API key" : "Cursor sign-in"
            return Status(executable: nil, signedIn: true, detail: detail, usesAPIKey: usesAPIKey)
        }
    }

    /// Model ids from `cursor-agent --list-models` (`<id> - <name>` lines).
    /// `auto` is left out: the default model setting is the same choice.
    static func parseCursorModels(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            // The tool pads some names with zero-width spaces.
            let clean = line.unicodeScalars.filter { $0.properties.isDefaultIgnorableCodePoint == false }
            let text = String(String.UnicodeScalarView(clean))
            guard let range = text.range(of: " - ") else { return nil }
            let id = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !id.contains(" "), id != "auto" else { return nil }
            return id
        }
    }

    static func cursorModels() async -> [String] {
        guard let executable = Self.cursor.locate() else { return [] }
        let result = await SubscriptionCLIRunner.capture(.cursor, executable: executable, arguments: ["--list-models"])
        return parseCursorModels(result.output)
    }
}

/// Errors of a subscription summary. Shown in alerts, so each says what to do.
enum SubscriptionCLIError: LocalizedError, Equatable {
    case notInstalled(SubscriptionCLI)
    case launchFailed(SubscriptionCLI, String)
    case paidSignIn(SubscriptionCLI, String)
    case failed(SubscriptionCLI, String)
    case emptyReply(SubscriptionCLI)
    case tooLong(SubscriptionCLI)
    /// The tool printed nothing for `seconds` and was stopped.
    case noOutput(SubscriptionCLI, seconds: TimeInterval)

    var errorDescription: String? {
        switch self {
        case let .notInstalled(tool):
            "\(tool.productName) is not installed. \(tool.installHint), then run `\(tool.loginCommand)` in Terminal."
        case let .launchFailed(tool, detail):
            "Could not start \(tool.productName): \(detail)."
        case let .paidSignIn(tool, detail):
            "\(tool.productName) is \(detail), not with a subscription, so a summary would cost money. "
                + "Run `\(tool.loginCommand)` in Terminal and sign in with the subscription account, "
                + "or select another backend in Settings → Summarization."
        case let .failed(tool, detail):
            "\(tool.productName) could not make the summary: \(detail) "
                + "If the sign-in is the problem, run `\(tool.loginCommand)` in Terminal and try again."
        case let .tooLong(tool):
            "The transcript is too long for \(tool.productName), which takes it as a command-line argument. "
                + "Select another backend in Settings → Summarization for this meeting."
        case let .noOutput(tool, seconds):
            "\(tool.productName) printed nothing for \(Int((seconds / 60).rounded())) minutes, so it was stopped. "
                + "Try again, or select another backend in Settings → Summarization."
        case let .emptyReply(tool):
            "\(tool.productName) returned no text. Try again, or select another model in Settings → Summarization."
        }
    }
}
