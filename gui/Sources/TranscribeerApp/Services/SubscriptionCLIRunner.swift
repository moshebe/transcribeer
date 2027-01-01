import Foundation
import os

/// Runs a subscription tool as a child process and turns its output into
/// summary stream events.
enum SubscriptionCLIRunner {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "SubscriptionCLI")

    /// Stream one summary. Cancelling the stream stops the tool.
    ///
    /// Refuses to start when the tool is signed in with an API key or another
    /// paid provider: such a run would cost money, which this backend promises
    /// not to do. A tool that is signed out starts and reports that itself.
    static func stream(
        _ tool: SubscriptionCLI,
        systemPrompt: String,
        userMessage: String,
        model: String
    ) async throws -> AsyncThrowingStream<SummarizationStreamEvent, Error> {
        guard let executable = tool.locate() else {
            throw SubscriptionCLIError.notInstalled(tool)
        }
        let status = await tool.status(executable: executable)
        if status.usesAPIKey {
            throw SubscriptionCLIError.paidSignIn(tool, status.detail ?? "signed in with an API key")
        }
        return try stream(
            tool,
            executable: executable,
            systemPrompt: systemPrompt,
            userMessage: userMessage,
            model: model
        )
    }

    /// `executable` is a parameter so a test can run a stand-in program.
    /// The tool is stopped when it prints nothing for `idleTimeout` seconds
    /// (by default the time for that tool), as measured by `now`.
    static func stream(
        _ tool: SubscriptionCLI,
        executable: URL,
        systemPrompt: String,
        userMessage: String,
        model: String,
        idleTimeout: TimeInterval? = nil,
        now: @escaping @Sendable () -> TimeInterval = IdleWatchdog.uptime,
    ) throws -> AsyncThrowingStream<SummarizationStreamEvent, Error> {
        let message = tool.standardInput(systemPrompt: systemPrompt, userMessage: userMessage)
        let arguments: [String]
        let input: Data?
        if tool.readsStandardInput {
            arguments = tool.arguments(systemPrompt: systemPrompt, model: model)
            input = Data(message.utf8)
        } else {
            guard message.utf8.count <= SubscriptionCLI.maxArgumentMessageBytes else {
                throw SubscriptionCLIError.tooLong(tool)
            }
            arguments = tool.arguments(systemPrompt: systemPrompt, model: model, userMessage: userMessage)
            input = nil
        }
        let child: ChildProcess
        do {
            try prepareWorkspace(for: tool)
            child = try ChildProcess.start(
                makeProcess(tool, executable: executable, arguments: arguments),
                input: input
            )
        } catch {
            throw SubscriptionCLIError.launchFailed(tool, error.localizedDescription)
        }
        logger.info("started \(tool.rawValue, privacy: .public) for a summary")

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await pump(
                        child,
                        tool: tool,
                        idleTimeout: idleTimeout ?? tool.idleTimeout,
                        now: now,
                        into: continuation
                    )
                    continuation.finish()
                } catch {
                    child.stop()
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                child.stop()
            }
        }
    }

    /// Stop every tool that still runs. Call when the app quits: a child
    /// process does not stop with its parent.
    static func stopAll() {
        ChildProcess.killAll()
    }

    // MARK: - Output

    /// What the tool's output said so far.
    private struct Outcome {
        var failure: String?
        var refusal: String?
        var sawText = false
        var completed = false

        mutating func apply(
            _ events: [SubscriptionCLIOutputParser.Event],
            to continuation: AsyncThrowingStream<SummarizationStreamEvent, Error>.Continuation
        ) {
            for event in events {
                switch event {
                case let .text(text):
                    sawText = true
                    continuation.yield(.textDelta(text))
                case let .completed(usage):
                    completed = true
                    continuation.yield(.completed(usage: usage))
                case let .failure(message):
                    failure = failure ?? message
                case let .refuse(detail):
                    refusal = refusal ?? detail
                }
            }
        }
    }

    private static func pump(
        _ child: ChildProcess,
        tool: SubscriptionCLI,
        idleTimeout: TimeInterval,
        now: @escaping @Sendable () -> TimeInterval,
        into continuation: AsyncThrowingStream<SummarizationStreamEvent, Error>.Continuation
    ) async throws {
        var parser = SubscriptionCLIOutputParser(tool: tool)
        var outcome = Outcome()
        // Stopping the tool closes its output, which ends the loop below.
        let watchdog = IdleWatchdog(timeout: idleTimeout, now: now) { child.stop() }
        defer { watchdog.stop() }
        for await line in child.lines {
            watchdog.touch()
            outcome.apply(parser.parse(line: line), to: continuation)
            // Stop before the tool sends a request that would be billed.
            if let refusal = outcome.refusal {
                child.stop()
                throw SubscriptionCLIError.paidSignIn(tool, refusal)
            }
        }
        if watchdog.didFire {
            logger.error("\(tool.rawValue, privacy: .public) printed nothing for \(idleTimeout, privacy: .public)s; stopped")
            throw SubscriptionCLIError.noOutput(tool, seconds: idleTimeout)
        }
        // A cancelled task leaves the loop before the pipe closes.
        try Task.checkCancellation()
        outcome.apply(parser.finish(), to: continuation)
        let status = await child.exit.value()

        if let failure = outcome.failure {
            throw SubscriptionCLIError.failed(tool, failure)
        }
        // Text without the tool's own "done" line is a reply that was cut
        // short. It must not be saved as a complete summary.
        if status != 0, !outcome.completed {
            let detail = child.errors.text.isEmpty ? "exit code \(status)." : child.errors.text
            throw SubscriptionCLIError.failed(
                tool,
                outcome.sawText ? "it stopped before the summary was complete. \(detail)" : detail
            )
        }
        guard outcome.sawText else { throw SubscriptionCLIError.emptyReply(tool) }
        if !outcome.completed { continuation.yield(.completed(usage: nil)) }
    }

    // MARK: - Status command

    /// Longest time a status command may take. On a busy Mac a tool can need
    /// more than 10 seconds to start, and a stopped check reads as "not signed in".
    static let captureTimeout: TimeInterval = 30

    /// Run a short command (a status check) and return what it printed.
    /// Both are empty when the command cannot start.
    static func capture(
        _ tool: SubscriptionCLI,
        executable: URL,
        arguments: [String]
    ) async -> (output: String, errors: String) {
        await capture(makeProcess(tool, executable: executable, arguments: arguments))
    }

    /// Run `process` to its end with a closed standard input and at most
    /// `captureTimeout` seconds. Both texts are empty when it cannot start.
    static func capture(_ process: Process) async -> (output: String, errors: String) {
        // `Process` is not `Sendable`; the queue block is its only user.
        nonisolated(unsafe) let process = process
        // The capture blocks its thread, so it must not run on a Swift concurrency thread.
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: captureBlocking(process))
            }
        }
    }

    private static func captureBlocking(_ process: Process) -> (output: String, errors: String) {
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return ("", "")
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + captureTimeout) {
            if process.isRunning { process.terminate() }
        }
        // Read both pipes at the same time: a full pipe would block the tool.
        let errorText = TailBuffer()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: group) {
            errorText.append(errors.fileHandleForReading.readDataToEndOfFile())
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        return (String(bytes: data, encoding: .utf8) ?? "", errorText.text)
    }

    private static func makeProcess(_ tool: SubscriptionCLI, executable: URL, arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = tool.childEnvironment(from: ProcessInfo.processInfo.environment)
        // An empty folder: the tool finds no project instructions and no repository there.
        process.currentDirectoryURL = workingDirectory
        return process
    }

    /// Write the files the tool needs (Cursor Agent's rules) into the working folder.
    private static func prepareWorkspace(for tool: SubscriptionCLI) throws {
        for (path, contents) in tool.workspaceFiles {
            let url = workingDirectory.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static let workingDirectory: URL = {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-subscription-cli", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}
