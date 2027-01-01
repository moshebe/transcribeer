import Foundation
import TranscribeerSessions

/// History rows by session folder. A row is read again only when the folder
/// stamp (`SessionFolders.stamp`) changed, so a refresh of a long history
/// costs a few `stat` calls per folder instead of opening every file and
/// every audio file. Safe to use from any thread.
final class SessionListCache: @unchecked Sendable {
    static let shared = SessionListCache()

    /// The rows of one sessions folder, newest first, and the folders the tag
    /// rules would change. The caller writes those on the main thread, where
    /// the other `meta.json` edits are made, so no write is lost.
    struct Listing: Sendable {
        let sessions: [Session]
        let needTagRules: [URL]
    }

    private struct Entry {
        let stamp: SessionFolderStamp
        let session: Session
        /// `nil` for a folder with no `meta.json` yet: the tag rules wait.
        let ruleInput: TagRuleInput?
        let tags: SessionTags
        /// `rulesVersion` the `needsRules` answer is for.
        var checkedRules: Int?
        var needsRules = false
    }

    private struct AudioEntry {
        let stamp: SessionFolderStamp.File
        let seconds: Double?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var audio: [String: AudioEntry] = [:]
    private var rules: TagRules?
    private var rulesVersion = 0

    // MARK: - Rows

    /// All rows in `sessionsDir`. Pass `rules` to get the folders the tag
    /// rules would change. Folders that changed are read in parallel.
    func load(sessionsDir: String, rules: TagRules? = nil) -> Listing {
        let root = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        let dirs = SessionFolders.list(root)
        let version = rules.map(rulesVersion(for:))

        var found = [Entry?](repeating: nil, count: dirs.count)
        var misses: [Int] = []
        for (index, dir) in dirs.enumerated() {
            guard let stamp = SessionFolders.stamp(of: dir) else { continue }
            if let entry = cached(dir.path), entry.stamp == stamp {
                found[index] = entry
            } else {
                misses.append(index)
            }
        }
        let built = build(misses.map { dirs[$0] })
        for (index, entry) in zip(misses, built) { found[index] = entry }

        var sessions: [Session] = []
        var needTagRules: [URL] = []
        var kept: [String: Entry] = [:]
        for case var entry? in found {
            if let rules, let version, entry.checkedRules != version {
                entry.needsRules = Self.needsRules(entry, rules: rules)
                entry.checkedRules = version
            }
            if rules != nil, entry.needsRules { needTagRules.append(entry.session.path) }
            sessions.append(entry.session)
            kept[entry.session.id] = entry
        }
        lock.withLock { entries = kept }
        return Listing(sessions: Self.sorted(sessions), needTagRules: needTagRules)
    }

    /// The row of one folder, read again when it changed. `nil` when the
    /// folder is gone. One edit updates one row this way.
    func row(_ dir: URL) -> Session? {
        guard let stamp = SessionFolders.stamp(of: dir) else {
            lock.withLock { _ = entries.removeValue(forKey: dir.path) }
            return nil
        }
        if let entry = cached(dir.path), entry.stamp == stamp { return entry.session }
        return build([dir]).first??.session
    }

    /// Newest first; the folder path breaks a tie, so the order is stable.
    static func sorted(_ sessions: [Session]) -> [Session] {
        sessions.sorted(by: isBefore)
    }

    static func isBefore(_ lhs: Session, _ rhs: Session) -> Bool {
        lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
    }

    // MARK: - Audio length

    /// Audio length of the session in `dir`. The file is opened only once
    /// while its stamp stays the same.
    func audioSeconds(in dir: URL) -> Double? {
        for name in SessionFiles.audioFiles {
            let url = dir.appendingPathComponent(name)
            guard let stamp = SessionFolders.fileStamp(url.path) else { continue }
            if let entry = lock.withLock({ audio[url.path] }), entry.stamp == stamp { return entry.seconds }
            let seconds = SessionFiles.audioDurationSeconds(of: url)
            lock.withLock { audio[url.path] = AudioEntry(stamp: stamp, seconds: seconds) }
            return seconds
        }
        return nil
    }

    // MARK: - Private

    private func cached(_ path: String) -> Entry? {
        lock.withLock { entries[path] }
    }

    private func rulesVersion(for rules: TagRules) -> Int {
        lock.withLock {
            if self.rules != rules {
                self.rules = rules
                rulesVersion += 1
            }
            return rulesVersion
        }
    }

    /// Read `dirs` in parallel and store what was read. The stamp is taken
    /// before the files are read: a file that changes during the read makes
    /// the stored stamp old, so the next load reads the folder again.
    private func build(_ dirs: [URL]) -> [Entry?] {
        guard !dirs.isEmpty else { return [] }
        var result = [Entry?](repeating: nil, count: dirs.count)
        let resultLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: dirs.count) { index in
            let dir = dirs[index]
            guard let stamp = SessionFolders.stamp(of: dir) else { return }
            let meta = SessionManager.readMeta(dir)
            let entry = Entry(
                stamp: stamp,
                session: SessionManager.sessionRow(dir, meta: meta),
                ruleInput: meta.isEmpty ? nil : TagRuleInput(meta: meta),
                tags: SessionTags(meta: meta),
            )
            resultLock.withLock { result[index] = entry }
        }
        lock.withLock {
            for case let entry? in result { entries[entry.session.id] = entry }
        }
        return result
    }

    private static func needsRules(_ entry: Entry, rules: TagRules) -> Bool {
        guard let input = entry.ruleInput else { return false }
        var tags = entry.tags
        tags.applyRules(rules.tags(for: input))
        return tags != entry.tags
    }
}
