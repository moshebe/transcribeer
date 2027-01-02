import Foundation
import os
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "session-index")

/// Keeps `index.jsonl`, `AGENTS.md` and `CLAUDE.md` in the sessions folder
/// up to date. Only the app writes them; `transcribeer-mcp` stays read-only.
///
/// - At app start (`configure`) the index is rebuilt from every session
///   folder, off the main thread.
/// - A changed session (`sessionChanged`) waits `delay`, so changes that
///   come close together cause one write.
/// - A deleted session (`sessionRemoved`) leaves the index at once.
/// - Every write goes to a temporary file that is then renamed, with mode
///   0600 (`PrivateFile`).
/// - Turned off, the app removes the files it wrote and nothing else.
///
/// All state lives on one serial queue. Callers on any thread only enqueue.
/// Nothing from the index goes into the system log.
final class SessionIndexWriter: @unchecked Sendable {
    static let shared = SessionIndexWriter()

    private let queue = DispatchQueue(label: "com.transcribeer.session-index", qos: .utility)
    private let delay: DispatchTimeInterval

    // Queue state.
    /// The sessions folder while the index is on.
    private var root: URL?
    private var entries: [String: SessionIndex.Entry] = [:]
    private var dirty: Set<String> = []
    /// The names the written lines use.
    private var book = PeopleBook()
    private var pending: DispatchWorkItem?
    private var lastWritten: Data?
    private var guidesWritten = false
    private var writes = 0
    /// Not queue state: reading it never waits for a rebuild that runs.
    private let isTerminating = OSAllocatedUnfairLock(initialState: false)

    init(delay: DispatchTimeInterval = .seconds(1)) {
        self.delay = delay
    }

    // MARK: - Calls

    /// Turn the index on or off for `sessionsDir`. On: rebuild it now, in
    /// the background. Off: remove the files the app wrote there.
    func configure(sessionsDir: String, enabled: Bool) {
        let root = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        queue.async { [self] in
            if enabled {
                start(root: root)
            } else {
                stop(removingFrom: root)
            }
        }
    }

    /// `dir`'s files or `meta.json` changed, or `dir` is new.
    func sessionChanged(_ dir: URL) {
        queue.async { [self] in
            guard let id = store?.id(ofFolder: dir) else { return }
            dirty.insert(id)
            if isTerminating.withLock({ $0 }) { writeDirty() } else { scheduleWrite() }
        }
        // The app ends after this call returns: wait for the write.
        if isTerminating.withLock({ $0 }) { queue.sync {} }
    }

    /// The user renamed or joined people: every line can have other names.
    func peopleChanged() {
        queue.async { [self] in
            guard store != nil else { return }
            rebuild()
        }
    }

    /// The app quits: write what waits, and write each later change at once
    /// (a title or a note that is saved by the quit itself).
    func appWillTerminate() {
        isTerminating.withLock { $0 = true }
        flush()
    }

    /// `dir` was deleted or moved to the Trash: its line leaves at once.
    func sessionRemoved(_ dir: URL) {
        queue.async { [self] in
            guard let id = store?.id(ofFolder: dir) else { return }
            dirty.remove(id)
            guard entries.removeValue(forKey: id) != nil else { return }
            writeIndex()
        }
    }

    /// Write pending changes now and wait for the queue. For tests and
    /// for app quit.
    func flush() {
        queue.sync { [self] in
            pending?.cancel()
            pending = nil
            writeDirty()
        }
    }

    /// Wait until queued calls ran, without writing pending changes.
    func waitForQueue() {
        queue.sync {}
    }

    /// Writes of `index.jsonl` so far. For tests.
    var writeCount: Int {
        queue.sync { writes }
    }

    // MARK: - Queue work

    /// A store for the sessions folder. Made again on each use, so a folder
    /// that did not exist at start resolves to its real path once it does.
    private var store: SessionStore? {
        root.map(SessionStore.init(root:))
    }

    private func start(root next: URL) {
        if let store, store.root != SessionStore(root: next).root, let root {
            stop(removingFrom: root)
        }
        root = next
        rebuild()
    }

    private func stop(removingFrom folder: URL) {
        pending?.cancel()
        pending = nil
        dirty = []
        entries = [:]
        lastWritten = nil
        guidesWritten = false
        root = nil
        Self.removeOwnFiles(from: folder)
    }

    /// Read every session again. Also fixes an index changed by hand.
    private func rebuild() {
        guard let store else { return }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: store.root.path, isDirectory: &isFolder), isFolder.boolValue
        else { return }
        let started = Date()
        book = store.peopleBook()
        entries = Dictionary(
            store.list().map { ($0.id, Self.entry(for: $0, in: store)) },
            uniquingKeysWith: { first, _ in first },
        )
        dirty = []
        lastWritten = nil
        guidesWritten = false
        writeIndex()
        let milliseconds = Int(Date().timeIntervalSince(started) * 1_000)
        logger.info(
            "index rebuilt: \(self.entries.count, privacy: .public) sessions, \(milliseconds, privacy: .public) ms",
        )
    }

    private func scheduleWrite() {
        guard pending == nil else { return }
        let item = DispatchWorkItem { [self] in
            pending = nil
            writeDirty()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func writeDirty() {
        guard let store, !dirty.isEmpty else { return }
        // A new meeting can bring the real name of a person in older ones.
        let next = store.peopleBook()
        guard next.keepsNames(of: book) else { return rebuild() }
        book = next
        for id in dirty {
            if let record = try? store.session(id: id, book: next) {
                entries[id] = Self.entry(for: record, in: store)
            } else {
                entries.removeValue(forKey: id)
            }
        }
        dirty = []
        writeIndex()
    }

    private func writeIndex() {
        guard let store else { return }
        let url = store.root.appendingPathComponent(SessionIndex.fileName)
        let data = SessionIndex.file(entries.values)
        if !guidesWritten {
            do {
                try AgentGuideFiles.write(in: store.root)
                guidesWritten = true
            } catch {
                logger.error("AGENTS.md write failed: \(error.localizedDescription, privacy: .private)")
            }
        }
        if data == lastWritten, FileManager.default.fileExists(atPath: url.path) { return }
        do {
            try PrivateFile.write(data, to: url)
            lastWritten = data
            writes += 1
        } catch {
            logger.error("index.jsonl write failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func entry(for record: SessionRecord, in store: SessionStore) -> SessionIndex.Entry {
        SessionIndex.Entry(
            record: record,
            durationSeconds: store.durationSeconds(of: record),
            outline: store.outline(of: record),
        )
    }

    /// `index.jsonl` when it looks like the app's, and the guides while
    /// they are the app's own.
    static func removeOwnFiles(from root: URL) {
        let index = root.appendingPathComponent(SessionIndex.fileName)
        if let data = FileManager.default.contents(atPath: index.path), SessionIndex.isOwnFile(data) {
            try? FileManager.default.removeItem(at: index)
        }
        AgentGuideFiles.remove(from: root)
    }
}
