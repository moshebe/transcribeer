import Foundation
import os.log

/// Import the user's shell environment so exports from `~/.zshrc` (or the
/// equivalent for bash/fish) are visible when the app is launched from Finder
/// or launchd, which otherwise start with a near-empty environment.
enum ShellEnvironment {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "shell-env")

    /// Max time to wait for the shell. A slow or stuck rc file must not block app start.
    static let timeout: TimeInterval = 5

    /// Shell invocation flags by shell name. Must include `-i` (interactive) so
    /// zsh sources `~/.zshrc` — `-l` alone only reads `~/.zprofile`. bash uses
    /// different rules but `-l -i` is the safe superset. fish ignores both.
    private static let flagsByShell: [String: [String]] = [
        "zsh": ["-l", "-i", "-c", "env"],
        "bash": ["-l", "-i", "-c", "env"],
        "fish": ["-l", "-c", "env"],
    ]

    static func load() {
        let shellPath = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let shellName = (shellPath as NSString).lastPathComponent
        let args = flagsByShell[shellName] ?? ["-l", "-i", "-c", "env"]

        guard
            let data = runCapturingOutput(executable: shellPath, arguments: args, timeout: timeout),
            let output = String(data: data, encoding: .utf8)
        else { return }

        var imported = 0
        let current = ProcessInfo.processInfo.environment
        for (key, value) in parse(output) where current[key] == nil {
            setenv(key, value, 0)
            imported += 1
        }
        logger.info("Imported \(imported) env vars from \(shellName) (\(args.joined(separator: " ")))")
    }

    /// Splits `env` output into key/value pairs. Lines with no `=` are skipped.
    static func parse(_ output: String) -> [(key: String, value: String)] {
        output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            guard let eqIdx = line.firstIndex(of: "=") else { return nil }
            return (String(line[line.startIndex..<eqIdx]), String(line[line.index(after: eqIdx)...]))
        }
    }

    /// Runs a command and returns its stdout.
    ///
    /// A background thread reads the pipe while the process runs. If the app
    /// waited for exit first, output larger than the pipe buffer would block both sides.
    /// Returns nil if the command does not start or does not finish within `timeout`.
    /// On timeout the process is terminated.
    static func runCapturingOutput(executable: String, arguments: [String], timeout: TimeInterval) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            logger.error("Failed to spawn \(executable): \(error.localizedDescription)")
            return nil
        }

        let reader = PipeReader(handle: pipe.fileHandleForReading)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            reader.readToEnd()
            done.signal()
        }

        guard done.wait(timeout: .now() + timeout) == .success else {
            proc.terminate()
            logger.error("\(executable) did not finish in \(timeout)s; using the current environment")
            return nil
        }
        proc.waitUntilExit()
        return reader.data
    }
}

// MARK: - PipeReader

/// Holds the bytes read on the background thread. The semaphore in
/// `runCapturingOutput` orders the write before the read.
private final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private(set) var data = Data()

    init(handle: FileHandle) {
        self.handle = handle
    }

    func readToEnd() {
        data = handle.readDataToEndOfFile()
    }
}
