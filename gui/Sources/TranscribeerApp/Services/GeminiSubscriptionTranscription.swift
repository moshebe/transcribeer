import AVFoundation
import Darwin
import Foundation
import os

/// Transcribes one audio chunk with Gemini through the Antigravity CLI
/// (`agy`), signed in with the user's Google account. No API key.
///
/// `CloudTranscriptionService` does the chunking, the retries, the progress
/// and the merge, as for the API backends. This type runs `agy` for one chunk:
/// it puts the chunk alone in a new empty folder, runs the tool there with the
/// rules of `AntigravityCLI.sessionSettings`, reads its JSON reply, deletes the
/// tool's saved conversation (it holds the transcript) and removes the folder.
enum GeminiSubscriptionTranscription {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "GeminiSubscription")

    /// Time given to the tool after `--print-timeout` before the app stops it.
    static let watchdogGrace: TimeInterval = 30

    struct Request: Sendable {
        var executable: URL
        var audioURL: URL
        var model: String
        var language: String?
        /// Length of the chunk. Sets the time limit, and segments that start
        /// after it are dropped.
        var chunkSeconds: Double
        /// Delete the tool's saved conversation after the run.
        var deleteConversation = true
    }

    /// Check that the tool is installed and signed in with a Google account.
    static func requireReady(executable: URL?) async throws -> URL {
        guard let executable else { throw GeminiSubscriptionError.notInstalled }
        let status = await AntigravityCLI.status(executable: executable)
        guard status.signedIn else { throw GeminiSubscriptionError.notSignedIn }
        if status.usesAPIKey {
            throw GeminiSubscriptionError.paidSignIn(status.detail ?? "signed in with another method")
        }
        // Fail at once, not after the first chunk, when the limit is used up.
        if let quota = await AntigravityCLI.quota(executable: executable), quota.remaining <= 0 {
            throw GeminiSubscriptionError.quotaReached(
                "the weekly limit is used up" + (quota.resetsAt.map { " until \($0)." } ?? ".")
            )
        }
        return executable
    }

    static func call(_ request: Request) async throws -> [CoreSegment] {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory
            .appendingPathComponent("transcribeer-agy-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: folder) }

        let audio = folder.appendingPathComponent(AntigravityCLI.audioFileName)
        try fileManager.copyItem(at: request.audioURL, to: audio)
        // The tool checks rules against the real path (`/private/var/...`).
        let resolved = realPath(audio.path)
        let audioPaths = resolved == audio.path ? [audio.path] : [audio.path, resolved]
        let timeout = AntigravityCLI.printTimeout(chunkSeconds: request.chunkSeconds)
        let duration = await audioDuration(audio) ?? request.chunkSeconds
        let process = AntigravityCLI.makeProcess(
            executable: request.executable,
            arguments: AntigravityCLI.arguments(
                audioPaths: audioPaths,
                model: request.model,
                language: request.language,
                durationMs: Int((duration * 1000).rounded(.down)),
                timeout: timeout
            ),
            directory: folder
        )

        let run = try await runToEnd(process, limit: TimeInterval(timeout) + watchdogGrace)
        let envelope = GeminiSubscriptionOutput.envelope(from: run.output)
        if request.deleteConversation, let id = envelope?.conversationID {
            await deleteConversation(id, executable: request.executable)
        }
        if run.cancelled { throw CancellationError() }
        if run.timedOut { throw GeminiSubscriptionError.timedOut(seconds: timeout) }
        guard let envelope else {
            let detail = run.errors.isEmpty ? "exit code \(run.status)" : run.errors
            throw GeminiSubscriptionError.badOutput("no JSON reply: \(detail)")
        }
        let segments = try GeminiSubscriptionOutput.segments(
            from: envelope,
            timeout: timeout,
            chunkSeconds: duration
        )
        logger.debug(
            "chunk done segments=\(segments.count, privacy: .public) turns=\(envelope.turns ?? -1, privacy: .public)"
        )
        return segments
    }

    // MARK: - Process

    private struct Run {
        var output: String
        var errors: String
        var status: Int32
        var timedOut: Bool
        var cancelled: Bool
    }

    /// Run the tool with a closed standard input until it exits, the task is
    /// cancelled, or `limit` seconds pass. Cancel and the limit stop the tool.
    private static func runToEnd(_ process: Process, limit: TimeInterval) async throws -> Run {
        let child: ChildProcess
        do {
            child = try ChildProcess.start(process, input: nil)
        } catch {
            throw GeminiSubscriptionError.launchFailed(error.localizedDescription)
        }
        let flags = RunFlags()
        let collected = OutputCollector(child.output)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit) {
            flags.markTimedOut()
            child.stop()
        }
        // Wait for the exit, not for the end of the pipe: a helper process the
        // tool started can keep the pipe open after the tool stops.
        let status = await withTaskCancellationHandler {
            await child.exit.value()
        } onCancel: {
            flags.markCancelled()
            child.stop()
        }
        let output = await collected.finish()
        return Run(
            output: output,
            errors: child.errors.text,
            status: status,
            timedOut: flags.timedOut,
            cancelled: flags.cancelled || Task.isCancelled
        )
    }

    /// The tool keeps every conversation on disk, with the transcript in it.
    private static func deleteConversation(_ id: String, executable: URL) async {
        guard UUID(uuidString: id) != nil else { return }
        let process = AntigravityCLI.makeProcess(
            executable: executable,
            arguments: ["conversations", "clean", "--yes", id],
            directory: nil
        )
        _ = await SubscriptionCLIRunner.capture(process)
    }

    /// Length of the audio file in seconds, or `nil` when it cannot be read.
    private static func audioDuration(_ url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let seconds = time.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// Flags set from other threads while a run goes on.
private final class RunFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var isTimedOut = false
    private var isCancelled = false

    var timedOut: Bool { lock.withLock { isTimedOut } }
    var cancelled: Bool { lock.withLock { isCancelled } }

    func markTimedOut() { lock.withLock { isTimedOut = true } }
    func markCancelled() { lock.withLock { isCancelled = true } }
}

/// Collects a pipe's data as it comes.
private final class OutputCollector: @unchecked Sendable {
    /// Longest wait for the rest of the data after the process exits.
    private static let drainLimit: TimeInterval = 2
    private let lock = NSLock()
    private var data = Data()
    private var ended = false
    private var lastChunk = Date()
    private let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            self.lock.withLock {
                if chunk.isEmpty { self.ended = true } else { self.data.append(chunk) }
                self.lastChunk = Date()
            }
            // Empty data means end of file. The handler must stop then, or it runs in a loop.
            if chunk.isEmpty { handle.readabilityHandler = nil }
        }
    }

    /// The text so far, after the pipe ends or stays quiet for a moment.
    func finish() async -> String {
        let start = Date()
        while Date().timeIntervalSince(start) < Self.drainLimit {
            let (done, quietFor) = lock.withLock { (ended, Date().timeIntervalSince(lastChunk)) }
            // The last write can still be on its way just after the exit.
            if done || (quietFor > 0.3 && Date().timeIntervalSince(start) > 0.1) { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        handle.readabilityHandler = nil
        let snapshot = lock.withLock { data }
        return String(bytes: snapshot, encoding: .utf8) ?? ""
    }
}

// MARK: - Output

/// Reads the one JSON object `agy --output-format json` prints:
/// `{"conversation_id", "status": "SUCCESS"|"ERROR", "response", "error",
///   "num_turns", "structured_output": {"segments": [...]}, "usage": {...}}`.
enum GeminiSubscriptionOutput {
    struct Envelope: Equatable {
        var conversationID: String?
        var status: String?
        var response: String?
        var error: String?
        var turns: Int?
        /// `structured_output` as JSON data, when present.
        var structured: Data?
    }

    struct Segment: Decodable {
        let start: Double
        let end: Double
        let text: String
    }

    private struct Reply: Decodable {
        let segments: [Segment]
    }

    /// The JSON object in `output`, or `nil` when there is none. The object
    /// is the last line that parses: a warning line can come before it.
    static func envelope(from output: String) -> Envelope? {
        let lines = output.split(whereSeparator: \.isNewline).reversed()
        for line in lines {
            guard
                let data = line.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                object["status"] != nil || object["conversation_id"] != nil
            else { continue }
            return Envelope(
                conversationID: object["conversation_id"] as? String,
                status: object["status"] as? String,
                response: object["response"] as? String,
                error: (object["error"] as? String) ?? (object["error"] as? [String: Any])?["message"] as? String,
                turns: object["num_turns"] as? Int,
                structured: object["structured_output"].flatMap { value in
                    guard JSONSerialization.isValidJSONObject(value) else { return nil }
                    return try? JSONSerialization.data(withJSONObject: value)
                }
            )
        }
        return nil
    }

    /// The segments of a reply, or the error it reports.
    static func segments(from envelope: Envelope, timeout: Int, chunkSeconds: Double) throws -> [CoreSegment] {
        if envelope.status?.uppercased() != "SUCCESS" {
            throw failure(envelope.error ?? "status \(envelope.status ?? "missing")", timeout: timeout)
        }
        // One turn is one prompt and one reply. More means the tool ran on
        // past the request, which this backend does not accept.
        if let turns = envelope.turns, turns != 1 {
            throw GeminiSubscriptionError.unexpectedTurns(turns)
        }
        let data = envelope.structured ?? envelope.response.flatMap { $0.data(using: .utf8) }
        guard let data, !data.isEmpty else {
            throw GeminiSubscriptionError.badOutput("empty reply")
        }
        let reply: Reply
        do {
            reply = try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            throw GeminiSubscriptionError.badOutput("the reply is not segment JSON")
        }
        // A start past the end of the chunk is invented text.
        let limit = chunkSeconds + 5
        return reply.segments.compactMap { segment in
            guard
                segment.start.isFinite, segment.end.isFinite,
                segment.start >= 0, segment.start <= limit
            else { return nil }
            return CoreSegment(start: segment.start, end: max(segment.start, segment.end), text: segment.text)
        }
    }

    static func failure(_ message: String, timeout: Int) -> GeminiSubscriptionError {
        let lowered = message.lowercased()
        if lowered.contains("authenticat") || lowered.contains("not logged in") || lowered.contains("sign in") {
            return .notSignedIn
        }
        if lowered.contains("quota") || lowered.contains("limit reached") || lowered.contains("weekly limit") {
            return .quotaReached(message.hasSuffix(".") ? message : message + ".")
        }
        if lowered.contains("timed out") || lowered.contains("timeout") || lowered.contains("deadline") {
            return .timedOut(seconds: timeout)
        }
        return .failed(message.hasSuffix(".") ? message : message + ".")
    }
}
