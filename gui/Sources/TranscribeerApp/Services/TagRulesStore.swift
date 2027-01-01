import Foundation
import os
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "tag-rules")

/// Reads and writes the word lists of the tag rules:
/// `~/.transcribeer/tag-rules.json`. A missing or damaged file gives the
/// default lists.
enum TagRulesStore {
    static let fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".transcribeer/tag-rules.json")

    /// Posted after `save` so open windows apply the new lists.
    static let didChangeNotification = Notification.Name("TagRulesStore.didChange")

    static func load(from url: URL = fileURL) -> TagRules {
        guard FileManager.default.fileExists(atPath: url.path) else { return TagRules() }
        do {
            return try JSONDecoder().decode(TagRules.self, from: Data(contentsOf: url))
        } catch {
            logger.error("tag-rules.json read failed: \(error.localizedDescription, privacy: .private)")
            return TagRules()
        }
    }

    /// Write `rules`. Returns `false` when the write failed.
    @discardableResult
    static func save(_ rules: TagRules, to url: URL = fileURL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rules).write(to: url, options: .atomic)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
            return true
        } catch {
            logger.error("tag-rules.json write failed: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    /// Word list as the user types it: words or phrases split by commas.
    static func words(from text: String) -> [String] {
        var keys: Set<String> = []
        return text.split(separator: ",")
            .compactMap { SessionTags.clean(String($0)) }
            .filter { keys.insert($0.lowercased()).inserted }
    }
}

/// Every tag the user can pick: the built-in tags, then the other tags in
/// use, by name. Each once, case ignored; the first spelling wins.
enum TagCatalog {
    static func allTags(sessions: [[String]], rules: TagRules = TagRules()) -> [String] {
        var keys: Set<String> = []
        let builtIn = (SessionTags.builtIn + rules.wordTags).filter { keys.insert(SessionTags.key($0)).inserted }
        let used = sessions.flatMap(\.self).filter { keys.insert(SessionTags.key($0)).inserted }
        return builtIn + used.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
