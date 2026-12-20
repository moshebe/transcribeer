import Darwin
import Foundation
import TranscribeerSessions

/// `transcribeer-mcp`: a read-only MCP server over stdio for the meetings in
/// the Transcribeer sessions folder.
///
/// An AI assistant starts it when the user adds it to the assistant's MCP
/// configuration; nothing else starts it. stdout carries protocol messages
/// only; logs go to stderr.
@main
enum TranscribeerMCPMain {
    static let usage = """
    Usage: transcribeer-mcp [--sessions-dir <folder>]

    A read-only MCP server (stdio) for the meetings recorded with Transcribeer.
    Add it to an AI assistant, for example:
      claude mcp add transcribeer -- /Applications/Transcribeer.app/Contents/MacOS/transcribeer-mcp

    The sessions folder is, in this order: --sessions-dir, $\(SessionsLocation.environmentKey),
    [paths] sessions_dir in ~/.transcribeer/config.toml, ~/.transcribeer/sessions.
    """

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.contains("--help") || arguments.contains("-h") {
            print(usage)
            return
        }
        if arguments.contains("--version") {
            print(version)
            return
        }
        let root: URL
        do {
            try checkArguments(arguments)
            root = try SessionsLocation.resolve(arguments: arguments, environment: ProcessInfo.processInfo.environment)
        } catch {
            log(error.localizedDescription)
            log(usage)
            exit(64)  // EX_USAGE
        }

        let store = SessionStore(root: root)
        if !FileManager.default.fileExists(atPath: store.root.path) {
            log("sessions folder not found: \(store.root.path) (no meetings until it exists)")
        }
        log("version \(version), sessions folder \(store.root.path)")
        // A closed stdout must end the process with an error from `write`,
        // not kill it with SIGPIPE in the middle of a line.
        signal(SIGPIPE, SIG_IGN)
        let server = MCPServer(tools: MeetingTools(store: store, timeZone: .current), version: version, log: log)
        server.run(readLine: { readLine(strippingNewline: true) }, write: writeLine)
    }

    /// Only `--sessions-dir <folder>` (or `--sessions-dir=<folder>`) is known.
    static func checkArguments(_ arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == SessionsLocation.argument {
                index += 2
            } else if argument.hasPrefix(SessionsLocation.argument + "=") {
                index += 1
            } else {
                throw SessionsLocation.UnknownArgument(argument: argument)
            }
        }
    }

    private static func writeLine(_ line: String) {
        do {
            try FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            log("stdout closed: \(error.localizedDescription)")
            exit(0)
        }
    }

    static func log(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data("transcribeer-mcp: \(message)\n".utf8))
    }
}

extension SessionsLocation {
    struct UnknownArgument: LocalizedError {
        let argument: String

        var errorDescription: String? { "Unknown argument: \(argument)" }
    }
}
