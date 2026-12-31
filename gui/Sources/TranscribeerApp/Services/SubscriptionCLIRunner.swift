import Foundation
import os

/// Runs a subscription tool as a child process and turns its output into
/// summary stream events.
enum SubscriptionCLIRunner {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "SubscriptionCLI")

    /// Stream one summary. Cancelling the stream stops the tool.
    static func stream(
        _ tool: SubscriptionCLI,
        systemPrompt: String,
        userMessage: String,
        model: String
    ) throws -> AsyncThrowingStream<SummarizationStreamEvent, Error> {
        guard let executable = tool.locate() else {
            throw SubscriptionCLIError.notInstalled(tool)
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
        let process = makeProcess(
            tool,
            executable: executable,
            arguments: tool.arguments(systemPrompt: systemPrompt, model: model)
        )
        let input = Pipe()
        let output = Pipe()
        let errors = TailBuffer()
        let errorPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorPipe
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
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
        let exit = ExitStatus()
        process.terminationHandler = { finished in
            exit.set(finished.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            errorPipe.fileHandleForReading.readabilityHandler = nil
            throw SubscriptionCLIError.launchFailed(tool, error.localizedDescription)
        }
        logger.info("started \(tool.rawValue, privacy: .public) for a summary")

        // A transcript is larger than a pipe buffer: write it while the
        // reader below drains the tool's output.
        let payload = Data(tool.standardInput(systemPrompt: systemPrompt, userMessage: userMessage).utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            try? input.fileHandleForWriting.write(contentsOf: payload)
            try? input.fileHandleForWriting.close()
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = SubscriptionCLIOutputParser(tool: tool)
                var failure: String?
                var sawText = false
                var completed = false
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        for event in parser.parse(line: line) {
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
                    let status = await exit.value()
                    errorPipe.fileHandleForReading.readabilityHandler = nil

                    if let failure {
                        throw SubscriptionCLIError.failed(tool, failure)
                    }
                    if status != 0, !sawText {
                        let detail = errors.text.isEmpty ? "exit code \(status)." : errors.text
                        throw SubscriptionCLIError.failed(tool, detail)
                    }
                    guard sawText else { throw SubscriptionCLIError.emptyReply(tool) }
                    if !completed { continuation.yield(.completed(usage: nil)) }
                    continuation.finish()
                } catch {
                    errorPipe.fileHandleForReading.readabilityHandler = nil
                    if process.isRunning { process.terminate() }
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// Run a short command (a status check) and return what it printed.
    /// Returns an empty string when the command cannot start.
    static func capture(_ tool: SubscriptionCLI, executable: URL, arguments: [String]) async -> String {
        await Task.detached(priority: .utility) {
            let process = makeProcess(tool, executable: executable, arguments: arguments)
            let output = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            // `codex login status` prints its answer on standard error.
            process.standardError = output
            do {
                try process.run()
            } catch {
                return ""
            }
            // Read before the wait: a full pipe would block the tool.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        }.value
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
            if data.count > Self.limit { data = data.suffix(Self.limit) }
        }
    }

    var text: String {
        let snapshot = lock.withLock { data }
        return String(bytes: snapshot, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
