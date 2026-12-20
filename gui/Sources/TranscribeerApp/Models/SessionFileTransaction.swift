import Foundation

/// The file operations a result commit or restore makes. Production uses
/// `.live`; tests inject a failure at a chosen step.
struct SessionFileOps: Sendable {
    var move: @Sendable (_ source: URL, _ dest: URL) throws -> Void
    /// Atomic write: the destination holds either the old or the new data.
    var write: @Sendable (_ data: Data, _ dest: URL) throws -> Void

    static let live = Self(
        move: { try FileManager.default.moveItem(at: $0, to: $1) },
        write: { try $0.write(to: $1, options: .atomic) },
    )
}

/// A group of moves and writes inside one session folder that undoes itself
/// when a step fails, so the folder goes back to how it was before.
///
/// Scratch files live in a hidden work folder in the session. It is removed
/// on success and after a clean rollback. If a rollback step fails too, the
/// work folder stays: it can hold the only copy of a result.
struct SessionFileTransaction {
    let work: URL
    private let ops: SessionFileOps
    private var undo: [() throws -> Void] = []

    init(session: URL, ops: SessionFileOps) throws {
        work = session.appendingPathComponent(".result-\(UUID().uuidString)", isDirectory: true)
        self.ops = ops
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    /// Write `data` to a new file in the work folder and return its URL.
    func stage(_ data: Data, as name: String) throws -> URL {
        let url = work.appendingPathComponent(name)
        try ops.write(data, url)
        return url
    }

    mutating func move(_ source: URL, to dest: URL) throws {
        try ops.move(source, dest)
        undo.append { try FileManager.default.moveItem(at: dest, to: source) }
    }

    mutating func moveIfPresent(_ source: URL, to dest: URL) throws {
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try move(source, to: dest)
    }

    /// Replace `dest` atomically; undo writes the old content back, or
    /// removes the file when there was none.
    mutating func overwrite(_ dest: URL, with data: Data) throws {
        let old = try? Data(contentsOf: dest)
        try ops.write(data, dest)
        undo.append {
            if let old {
                try old.write(to: dest, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: dest)
            }
        }
    }

    /// Run `body`; on error undo every step made so far and rethrow.
    static func run(
        in session: URL,
        ops: SessionFileOps,
        _ body: (inout Self) throws -> Void,
    ) throws {
        var transaction = try Self(session: session, ops: ops)
        do {
            try body(&transaction)
        } catch {
            if transaction.rollback() {
                try? FileManager.default.removeItem(at: transaction.work)
            }
            throw error
        }
        try? FileManager.default.removeItem(at: transaction.work)
    }

    /// Undo in reverse order. Returns `false` when a step could not be undone.
    private func rollback() -> Bool {
        var clean = true
        for step in undo.reversed() {
            do { try step() } catch { clean = false }
        }
        return clean
    }
}
