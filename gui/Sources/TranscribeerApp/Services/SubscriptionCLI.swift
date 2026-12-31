import Foundation

/// A coding-agent command-line tool the user has signed in to with a paid
/// subscription (Claude Code with a Claude plan, Codex with a ChatGPT plan).
///
/// The app runs the tool in its non-interactive mode for a summary. The tool
/// does the sign-in and the request itself, so the app stores no credential
/// and the usage counts against the subscription, not against an API key.
enum SubscriptionCLI: String, CaseIterable, Sendable {
    case claude
    case codex

    var executableName: String { rawValue }

    var productName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// The command the user runs in Terminal to sign in.
    var loginCommand: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        }
    }

    var installHint: String {
        switch self {
        case .claude: "Install Claude Code: brew install --cask claude-code"
        case .codex: "Install Codex: brew install codex"
        }
    }

    // MARK: - Locate

    /// Folders searched before `PATH`: an app started from Finder or launchd
    /// does not always have the shell's `PATH`.
    private static var candidateFolders: [String] {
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
        let pathFolders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (Self.candidateFolders + pathFolders)
            .map { "\($0)/\(executableName)" }
            .first(where: isExecutable)
            .map { URL(fileURLWithPath: $0) }
    }

    // MARK: - Invocation

    /// Variables that make the tool bill an API key or another cloud account
    /// instead of the subscription. The child process does not get them.
    var billingVariables: Set<String> {
        switch self {
        case .claude:
            [
                "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
            ]
        case .codex:
            ["OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"]
        }
    }

    func childEnvironment(from environment: [String: String]) -> [String: String] {
        var child = environment.filter { !billingVariables.contains($0.key) }
        // The tool starts helper programs (node, git); keep the usual folders reachable.
        let path = child["PATH"] ?? "/usr/bin:/bin"
        child["PATH"] = (Self.candidateFolders + [path]).joined(separator: ":")
        return child
    }

    /// `default` (or an empty name) lets the tool select its own model.
    static let defaultModelName = "default"

    /// Arguments for one summary. The transcript goes to standard input.
    ///
    /// Both tools run with no tools or with a read-only sandbox, save no
    /// session, and ignore the user's own agent configuration: a summary must
    /// not depend on hooks, MCP servers or instructions set up for coding.
    func arguments(systemPrompt: String, model: String) -> [String] {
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
            ]
            if !usesDefaultModel { arguments += ["--model", model] }
            // `-` reads the prompt from standard input.
            return arguments + ["-"]
        }
    }

    /// The text written to the tool's standard input.
    ///
    /// Claude Code takes the system prompt as an argument. Codex has no such
    /// argument, so the instructions go first in the one message it reads.
    func standardInput(systemPrompt: String, userMessage: String) -> String {
        switch self {
        case .claude:
            userMessage
        case .codex:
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
        let arguments = self == .claude ? ["auth", "status"] : ["login", "status"]
        let output = await SubscriptionCLIRunner.capture(self, executable: executable, arguments: arguments)
        var status = Self.parseStatus(self, output: output)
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
            let isSubscription = method == "claude.ai"
            let detail = isSubscription
                ? "Claude subscription" + (plan.map { " (\($0))" } ?? "")
                : "signed in with \(method.isEmpty ? "an API key" : method)"
            return Status(executable: nil, signedIn: true, detail: detail, usesAPIKey: !isSubscription)
        case .codex:
            // The line can follow warnings, so search every line.
            let lines = output.lowercased().split(whereSeparator: \.isNewline)
            guard let lowered = lines.first(where: { $0.hasPrefix("logged in") }) else {
                return Status(executable: nil, signedIn: false, detail: nil, usesAPIKey: false)
            }
            let usesAPIKey = lowered.contains("api key")
            let detail = usesAPIKey ? "signed in with an API key" : "ChatGPT subscription"
            return Status(executable: nil, signedIn: true, detail: detail, usesAPIKey: usesAPIKey)
        }
    }
}

/// Errors of a subscription summary. Shown in alerts, so each says what to do.
enum SubscriptionCLIError: LocalizedError, Equatable {
    case notInstalled(SubscriptionCLI)
    case launchFailed(SubscriptionCLI, String)
    case failed(SubscriptionCLI, String)
    case emptyReply(SubscriptionCLI)

    var errorDescription: String? {
        switch self {
        case let .notInstalled(tool):
            "\(tool.productName) is not installed. \(tool.installHint), then run `\(tool.loginCommand)` in Terminal."
        case let .launchFailed(tool, detail):
            "Could not start \(tool.productName): \(detail)."
        case let .failed(tool, detail):
            "\(tool.productName) could not make the summary: \(detail) "
                + "If the sign-in is the problem, run `\(tool.loginCommand)` in Terminal and try again."
        case let .emptyReply(tool):
            "\(tool.productName) returned no text. Try again, or select another model in Settings → Summarization."
        }
    }
}
