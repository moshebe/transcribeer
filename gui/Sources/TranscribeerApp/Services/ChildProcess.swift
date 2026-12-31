import Foundation

// MARK: - Child process

/// One running tool: its pipes, its exit code, and how to stop it.
final class ChildProcess: @unchecked Sendable {
    /// Time between the polite stop signal and the forced one.
    private static let killDelay: TimeInterval = 3

    private static let lock = NSLock()
    nonisolated(unsafe) private static var running: [ObjectIdentifier: ChildProcess] = [:]

    /// The tool's standard output, one element for each line, until the
    /// pipe closes. A dispatch queue reads the pipe: a read on a Swift
    /// concurrency thread blocks that thread, and a few tools that wait can
    /// then stop every other task on a machine with few cores.
    /// Use it or `output`, not both: the pipe has one reader.
    private(set) lazy var lines: AsyncStream<String> = Self.lineStream(output)
    /// The raw standard output, for a caller that collects it whole.
    let output: FileHandle
    let errors = TailBuffer()
    let exit = ExitStatus()
    private let process: Process

    private init(process: Process, output: FileHandle) {
        self.process = process
        self.output = output
    }

    private static func lineStream(_ handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            let splitter = LineSplitter()
            handle.readabilityHandler = { handle in
                let chunk = handle.availableData
                for line in splitter.append(chunk) { continuation.yield(line) }
                // Empty data means end of file. The handler must stop then, or it runs in a loop.
                guard chunk.isEmpty else { return }
                handle.readabilityHandler = nil
                continuation.finish()
            }
        }
    }

    /// Start `process`. `payload` goes to its standard input, which then
    /// closes; `nil` gives the tool a closed standard input at once (some
    /// tools wait for input when it stays open). Throws the launch error.
    static func start(_ process: Process, input payload: Data?) throws -> ChildProcess {
        let input = Pipe()
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardInput = payload == nil ? FileHandle.nullDevice : input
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
            throw error
        }
        lock.withLock {
            if process.isRunning { running[key] = child }
        }

        guard let payload else { return child }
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

/// Cuts a byte stream into text lines. Only the pipe's handler calls it,
/// one call at a time.
final class LineSplitter: @unchecked Sendable {
    private var pending = Data()

    /// The complete lines after `chunk`. An empty chunk is the end of the
    /// stream: it gives the last line, which has no line end.
    func append(_ chunk: Data) -> [String] {
        pending.append(chunk)
        var lines: [String] = []
        while let end = pending.firstIndex(of: 0x0A) {
            lines.append(Self.text(pending[pending.startIndex..<end]))
            pending = Data(pending[pending.index(after: end)...])
        }
        if chunk.isEmpty, !pending.isEmpty {
            lines.append(Self.text(pending))
            pending = Data()
        }
        return lines.filter { !$0.isEmpty }
    }

    private static func text(_ bytes: Data) -> String {
        var bytes = bytes
        if bytes.last == 0x0D { bytes.removeLast() }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }
}

/// The exit code of a child process, delivered once by its termination handler.
final class ExitStatus: @unchecked Sendable {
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
final class TailBuffer: @unchecked Sendable {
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
