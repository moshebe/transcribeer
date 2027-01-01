import Foundation
import TranscribeerSessions

// MARK: - Tags

extension SessionManager {
    /// Tags of the session in `dir`.
    static func tags(_ dir: URL) -> SessionTags {
        SessionTags(meta: readMeta(dir))
    }

    /// Change the tags of `dir` and write `meta.json` when they changed.
    /// Returns the tags on disk after the change.
    @discardableResult
    static func updateTags(_ dir: URL, _ change: (inout SessionTags) -> Void) -> SessionTags {
        var meta = readMeta(dir)
        let old = SessionTags(meta: meta)
        var new = old
        change(&new)
        guard new != old else { return old }
        new.write(into: &meta)
        writeMeta(dir, meta)
        return new
    }

    /// The user adds `tag` to every session in `dirs`.
    static func addTag(_ tag: String, to dirs: [URL]) {
        for dir in dirs { updateTags(dir) { $0.add(tag) } }
    }

    /// The user removes `tag` from every session in `dirs`.
    static func removeTag(_ tag: String, from dirs: [URL]) {
        for dir in dirs { updateTags(dir) { $0.remove(tag) } }
    }

    /// Apply the local tag rules to one session. Returns `true` when
    /// `meta.json` changed.
    @discardableResult
    static func applyTagRules(_ dir: URL, rules: TagRules) -> Bool {
        let meta = readMeta(dir)
        // A folder with no meta.json yet (recording just started) waits.
        guard !meta.isEmpty else { return false }
        let wanted = rules.tags(for: TagRuleInput(meta: meta))
        var tags = SessionTags(meta: meta)
        let old = tags
        tags.applyRules(wanted)
        guard tags != old else { return false }
        var updated = meta
        tags.write(into: &updated)
        writeMeta(dir, updated)
        return true
    }

    /// Apply the tag rules to every session folder in `sessionsDir`, except
    /// those `skip` returns `true` for (a session the pipeline still writes).
    /// Local and cheap: reads `meta.json` only, and writes it only on a change.
    @discardableResult
    static func applyTagRules(sessionsDir: String, rules: TagRules, skip: (URL) -> Bool = { _ in false }) -> Int {
        let dir = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles,
        ) else { return 0 }
        return contents
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .filter { !skip($0) && applyTagRules($0, rules: rules) }
            .count
    }
}
