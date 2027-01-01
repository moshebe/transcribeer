import Foundation
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "usage-ledger")

/// The running record of paid and free runs: `~/.transcribeer/usage.jsonl`.
///
/// A re-run replaces the `transcription_meta` or `summarization_meta` of a
/// session (one previous version stays in `previous/`), and a deleted session
/// takes its records with it. This file keeps one line for each finished run,
/// so those still count. The first line holds the date the file started: the
/// Usage page is complete from that date.
///
/// A line has the month, the stage, the service, the model, the counts and
/// the estimated cost. No title, no session id. Safe to use from any thread.
final class UsageLedger: @unchecked Sendable {
    static let shared = UsageLedger(url: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".transcribeer/usage.jsonl"))

    struct Contents: Equatable, Sendable {
        /// When the file started. `nil` when there is no file yet.
        let startedAt: Date?
        let records: [UsageRecord]

        static let empty = Self(startedAt: nil, records: [])
    }

    let url: URL
    private let lock = NSLock()
    /// Lines are written only after `start`: the app calls it at launch, so
    /// a test run never writes into the user's home folder.
    private var isStarted = false

    init(url: URL) {
        self.url = url
    }

    /// Make the file with its start line, if it is not there. Called at app
    /// launch, so the record starts before the first run.
    func start(now: Date = Date()) {
        lock.withLock {
            isStarted = true
            _ = createIfMissing(now: now)
        }
    }

    /// Add one line. Makes the file first when it is missing. Does nothing
    /// before `start`.
    func append(_ record: UsageRecord, now: Date = Date()) {
        guard let line = Self.line(record.jsonObject()) else { return }
        lock.withLock {
            guard isStarted, createIfMissing(now: now) else { return }
            do {
                let handle = try FileHandle(forUpdating: url)
                defer { try? handle.close() }
                let end = try handle.seekToEnd()
                var data = Data()
                if end > 0 {
                    // A line cut short by a crash must not join the new one.
                    try handle.seek(toOffset: end - 1)
                    if handle.readData(ofLength: 1) != Data("\n".utf8) { data.append(Data("\n".utf8)) }
                    try handle.seekToEnd()
                }
                data.append(line)
                try handle.write(contentsOf: data)
            } catch {
                logger.error("usage append failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    /// Everything in the file. A line that does not parse is skipped.
    func read() -> Contents {
        guard let data = lock.withLock({ try? Data(contentsOf: url) }) else { return .empty }
        var startedAt: Date?
        var records: [UsageRecord] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if let started = object["started_at"] as? String {
                startedAt = startedAt ?? SessionManager.isoFormatter.date(from: started)
            } else if let record = UsageRecord(jsonObject: object) {
                records.append(record)
            }
        }
        return Contents(startedAt: startedAt, records: records)
    }

    // MARK: - Private

    /// `false` when the file could not be made. Call with `lock` held.
    private func createIfMissing(now: Date) -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { return true }
        let started = ["started_at": SessionManager.isoFormatter.string(from: now), "version": 1] as [String: Any]
        guard let line = Self.line(started) else { return false }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try line.write(to: url, options: .withoutOverwriting)
            return true
        } catch {
            logger.error("usage file create failed: \(error.localizedDescription, privacy: .private)")
            return fm.fileExists(atPath: url.path)
        }
    }

    private static func line(_ object: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        data.append(Data("\n".utf8))
        return data
    }
}
