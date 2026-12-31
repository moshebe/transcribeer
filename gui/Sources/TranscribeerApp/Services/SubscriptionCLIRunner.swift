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
    static func stream(
        _ tool: SubscriptionCLI,
        executable: URL,
        systemPrompt: String,
        userMessage: String,
        model: String
    ) throws -> AsyncThrowingStream<SummarizationStreamEvent, Error> {
        let child = try ChildProcess.start(
            makeProcess(
                tool,
                executable: executable,
                arguments: tool.arguments(systemPrompt: systemPrompt, model: model)
            ),
            tool: tool,
            input: Data(tool.standardInput(systemPrompt: systemPrompt, userMessage: userMessage).utf8)
        )
        logger.info("started \(tool.rawValue, privacy: .public) for a summary")

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await pump(child, tool: tool, into: continuation)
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
                }
            }
        }
    }

    private static func pump(
        _ child: ChildProcess,
        tool: SubscriptionCLI,
        into continuation: AsyncThrowingStream<SummarizationStreamEvent, Error>.Continuation
    ) async throws {
        var parser = SubscriptionCLIOutputParser(tool: tool)
        var outcome = Outcome()
        for try await line in child.output.bytes.lines {
            outcome.apply(parser.parse(line: line), to: continuation)
        }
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

    /// Longest time a status command may take.
    static let captureTimeout: TimeInterval = 10

    /// Run a short command (a status check) and return what it printed.
    /// Both are empty when the command cannot start.
    static func capture(
        _ tool: SubscriptionCLI,
        executable: URL,
        arguments: [String]
    ) async -> (output: String, errors: String) {
        await Task.detached(priority: .utility) {
            captureBlocking(tool, executable: executable, arguments: arguments)
        }.value
    }

    private static func captureBlocking(
        _ tool: SubscriptionCLI,
        executable: URL,
        arguments: [String]
    ) -> (output: String, errors: String) {
        let process = makeProcess(tool, executable: executable, arguments: arguments)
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

    private static let workingDirectory: URL = {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-subscription-cli", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}

// MARK: - Child process

/// One running tool: its pipes, its exit code, and how to stop it.
private final class ChildProcess: @unchecked Sendable {
    /// Time between the polite stop signal and the forced one.
    private static let killDelay: TimeInterval = 3

    private static let lock = NSLock()
    nonisolated(unsafe) private static var running: [ObjectIdentifier: ChildProcess] = [:]

    let output: FileHandle
    let errors = TailBuffer()
    let exit = ExitStatus()
    private let process: Process

    private init(process: Process, output: FileHandle) {
        self.process = process
        self.output = output
    }

    static func start(_ process: Process, tool: SubscriptionCLI, input payload: Data) throws -> ChildProcess {
        let input = Pipe()
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorPipe
        let child = ChildProcess(process: process, output: output.fileHandleForReading)

        errorPipe.fileHandleForReading.readabilityHandler = { [errors = child.errors] handle in
            let chunk = handle.availableData
            // Empty data means end of file. The handler must stop then, or it runs in a loop.
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errors.append(chunk)
            }
        }
        // `waitUntilExit` needs a run loop and can wait forever on a
        // concurrency thread. The termination handler has no such need.
        let key = ObjectIdentifier(child)
        process.terminationHandler = { [exit = child.exit] finished in
            _ = lock.withLock { running.removeValue(forKey: key) }
            exit.set(finished.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            errorPipe.fileHandleForReading.readabilityHandler = nil
            throw SubscriptionCLIError.launchFailed(tool, error.localizedDescription)
        }
        lock.withLock {
            if process.isRunning { running[key] = child }
        }

        // A transcript is larger than a pipe buffer: write it while the
        // caller drains the tool's output.
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            // A tool that exits before it reads everything closes the pipe.
            // Without this the write then kills the whole app with SIGPIPE.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? writer.write(contentsOf: payload)
            try? writer.close()
        }
        return child
    }

    /// Ask the tool to stop; force it when it does not.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let process = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killDelay) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    static func killAll() {
        let children = lock.withLock { Array(running.values) }
        for child in children where child.process.isRunning {
            kill(child.process.processIdentifier, SIGKILL)
        }
    }
}

/// The exit code of a child process, delivered once by its termination handler.
private final class ExitStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var waiter: CheckedContinuation<Int32, Never>?

    func set(_ value: Int32) {
        let pending = lock.withLock { () -> CheckedContinuation<Int32, Never>? in
            status = value
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(returning: value)
    }

    func value() async -> Int32 {
        await withCheckedContinuation { continuation in
            let known = lock.withLock { () -> Int32? in
                if status == nil { waiter = continuation }
                return status
            }
            if let known { continuation.resume(returning: known) }
        }
    }
}

/// Keeps the last part of a tool's error output for an error message.
/// Session contents never go here: the tools print diagnostics only.
private final class TailBuffer: @unchecked Sendable {
    private static let limit = 600
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock {
            data.append(chunk)
            guard data.count > Self.limit else { return }
            // The cut can fall inside a character: drop the rest of that
            // character, or the text does not decode at all.
            data = Data(data.suffix(Self.limit).drop { $0 & 0xC0 == 0x80 })
        }
    }

    var text: String {
        let snapshot = lock.withLock { data }
        return String(bytes: snapshot, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
