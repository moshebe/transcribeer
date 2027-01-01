import Foundation
import os
import TranscribeerCore
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "history-search")

// MARK: - Public types

/// Where in a session a search query matched.
enum HistorySearchField: Int, CaseIterable, Sendable {
    case title
    case participants
    case notes
    case summary
    case transcript
}

/// One line of context around a match, split so the view can emphasize the
/// match without any offset math.
struct HistorySearchSnippet: Equatable, Sendable {
    let prefix: String
    let match: String
    let suffix: String

    var plainText: String { prefix + match + suffix }
}

/// Content match of one session. Title matches are not reported here: the
/// caller checks them with ``HistorySearchService/matchesTitle(_:query:)``
/// on data it already has in memory.
struct HistorySearchHit: Equatable, Sendable {
    /// First field (in `participants`, `notes`, `summary`, `transcript` order)
    /// that contains the query. Drives the snippet and the tab to open.
    let field: HistorySearchField
    let snippet: HistorySearchSnippet
}

/// A session the service should search. `id` comes back as the key of the result.
struct HistorySearchTarget: Equatable, Sendable {
    let id: String
    let path: URL
}

// MARK: - Folding

/// Case- and diacritic-insensitive text folding shared by the index and the
/// query, so both sides compare the same way.
enum HistorySearchFolding {
    static let compareOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    static func fold(_ text: String) -> String {
        let folded = text.folding(options: compareOptions, locale: nil)
        return stripHebrewPoints(folded)
    }

    /// Foundation's diacritic folding keeps Hebrew vowel points (niqqud) and
    /// cantillation marks, so strip them here. `String.range(of:options:)`
    /// already ignores them, which keeps snippet lookup consistent.
    private static func stripHebrewPoints(_ text: String) -> String {
        // Hebrew is U+0590...U+05FF, which UTF-8 encodes with lead byte 0xD6 or 0xD7.
        guard text.utf8.contains(where: { $0 == 0xD6 || $0 == 0xD7 }) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !isHebrewPoint($0) })
        return String(scalars)
    }

    private static func isHebrewPoint(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0591...0x05BD, 0x05BF, 0x05C1...0x05C2, 0x05C4...0x05C5, 0x05C7: true
        default: false
        }
    }

    /// Trimmed query, or `nil` when nothing is left to search for.
    static func normalizedQuery(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Service

/// Full-text search over session content (participants, notes, summary,
/// transcript) with an in-memory index.
///
/// - No SwiftUI and no main-actor work: file reads and folding happen on this
///   actor. Callers `await` the result from a cancellable task.
/// - The index keeps, per session, the folded and the original lines of every
///   field. An entry is reused while the modification dates of `meta.json`,
///   `summary.md` and `transcript.txt` stay the same, and dropped when the
///   session leaves the target list.
/// - Nothing is written to disk.
actor HistorySearchService {
    /// Snippet size limits, in characters.
    struct SnippetLimits: Sendable {
        var before = 12
        var after = 80
    }

    private struct FieldText: Sendable {
        let original: [String]
        let folded: [String]

        init(lines: [String]) {
            original = lines
            // Fold the whole field in one call (much cheaper than per line).
            // Folding never adds or removes line breaks; if it ever did, the
            // per-line path keeps the two arrays aligned.
            let joined = HistorySearchFolding.fold(lines.joined(separator: "\n"))
            let split = joined.components(separatedBy: "\n")
            folded = split.count == lines.count ? split : lines.map(HistorySearchFolding.fold)
        }

        static let empty = Self(lines: [])
    }

    private struct Fingerprint: Equatable, Sendable {
        let meta: Date?
        let summary: Date?
        let transcript: Date?
    }

    private struct Entry: Sendable {
        let fingerprint: Fingerprint
        /// Indexed by `HistorySearchField.rawValue`; the title slot stays empty.
        let fields: [FieldText]
    }

    private var index: [String: Entry] = [:]
    private let limits: SnippetLimits

    /// How many sessions were (re)read from disk since creation. Lets tests
    /// prove cache reuse and invalidation without timing.
    private(set) var indexBuildCount = 0

    init(limits: SnippetLimits = SnippetLimits()) {
        self.limits = limits
    }

    /// `true` when `title` contains `query`, ignoring case and diacritics.
    nonisolated static func matchesTitle(_ title: String, query: String) -> Bool {
        guard let query = HistorySearchFolding.normalizedQuery(query) else { return false }
        return title.range(of: query, options: HistorySearchFolding.compareOptions) != nil
    }

    /// Search `targets` for `query`. Returns hits keyed by `HistorySearchTarget.id`.
    /// Throws `CancellationError` soon after the surrounding task is cancelled.
    func search(query rawQuery: String, in targets: [HistorySearchTarget]) async throws -> [String: HistorySearchHit] {
        pruneIndex(keeping: Set(targets.map(\.id)))
        guard let query = HistorySearchFolding.normalizedQuery(rawQuery) else { return [:] }
        let foldedQuery = HistorySearchFolding.fold(query)

        try await refreshIndex(for: targets)

        var hits: [String: HistorySearchHit] = [:]
        for target in targets {
            try Task.checkCancellation()
            guard let entry = index[target.id] else { continue }
            if let hit = firstHit(in: entry, query: query, foldedQuery: foldedQuery) {
                hits[target.id] = hit
            }
        }
        return hits
    }

    // MARK: - Matching

    private func firstHit(in entry: Entry, query: String, foldedQuery: String) -> HistorySearchHit? {
        let order: [HistorySearchField] = [.participants, .notes, .summary, .transcript]
        for field in order {
            let text = entry.fields[field.rawValue]
            guard let lineIndex = text.folded.firstIndex(where: { $0.contains(foldedQuery) }) else { continue }
            let snippet = makeSnippet(from: text.original[lineIndex], query: query)
            return HistorySearchHit(field: field, snippet: snippet)
        }
        return nil
    }

    /// Builds a one-line snippet around the first match in `line`. The match
    /// is located in the original line, so the emphasized text is exactly
    /// what the user sees in the session.
    private func makeSnippet(from line: String, query: String) -> HistorySearchSnippet {
        let text = Self.stripMarkdownMarker(line)
        guard let range = text.range(of: query, options: HistorySearchFolding.compareOptions) else {
            // Folding and the in-line search disagreed (rare Unicode case):
            // still show the start of the line, without emphasis.
            let head = String(text.prefix(limits.before + limits.after))
            return HistorySearchSnippet(prefix: head, match: "", suffix: "")
        }
        let start = Self.wordStart(
            text.index(range.lowerBound, offsetBy: -limits.before, limitedBy: text.startIndex) ?? text.startIndex,
            in: text,
            before: range.lowerBound,
        )
        let end = text.index(range.upperBound, offsetBy: limits.after, limitedBy: text.endIndex)
            ?? text.endIndex
        let before = String(text[start..<range.lowerBound])
        let leading = start > text.startIndex ? "\u{2026}" : ""
        let trailing = end < text.endIndex ? "\u{2026}" : ""
        return HistorySearchSnippet(
            prefix: leading + before.trimmingLeadingSpace(afterEllipsis: !leading.isEmpty),
            match: String(text[range]),
            suffix: String(text[range.upperBound..<end]) + trailing,
        )
    }

    /// `index`, or the start of the next word when it is inside a word.
    private static func wordStart(_ index: String.Index, in text: String, before end: String.Index) -> String.Index {
        guard index > text.startIndex, !text[text.index(before: index)].isWhitespace else { return index }
        return text[index..<end].firstIndex(where: \.isWhitespace) ?? index
    }

    /// Removes list/heading markers so a summary snippet reads as prose.
    private static func stripMarkdownMarker(_ line: String) -> String {
        var text = Substring(line.trimmingCharacters(in: .whitespaces))
        while let first = text.first, "#>-*".contains(first) {
            text = text.dropFirst()
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Index

    private func pruneIndex(keeping ids: Set<String>) {
        if index.count > ids.count || !index.keys.allSatisfy(ids.contains) {
            index = index.filter { ids.contains($0.key) }
        }
    }

    /// Reads and folds every session whose files changed, on all cores.
    /// Entries are stored after each batch, so a cancelled search keeps the
    /// work it finished.
    private func refreshIndex(for targets: [HistorySearchTarget]) async throws {
        let stale = targets.compactMap { target -> (HistorySearchTarget, Fingerprint)? in
            let fingerprint = Self.fingerprint(of: target.path)
            if let cached = index[target.id], cached.fingerprint == fingerprint { return nil }
            return (target, fingerprint)
        }
        let width = max(2, ProcessInfo.processInfo.activeProcessorCount)
        for batch in stride(from: 0, to: stale.count, by: width * 2) {
            try Task.checkCancellation()
            let slice = stale[batch..<min(batch + width * 2, stale.count)]
            let built = try await withThrowingTaskGroup(of: (String, Entry).self) { group in
                for (target, fingerprint) in slice {
                    group.addTask { (target.id, try Self.buildEntry(for: target.path, fingerprint: fingerprint)) }
                }
                var result: [String: Entry] = [:]
                for try await (id, entry) in group { result[id] = entry }
                return result
            }
            index.merge(built) { _, new in new }
            indexBuildCount += built.count
        }
    }

    nonisolated private static func fingerprint(of dir: URL) -> Fingerprint {
        Fingerprint(
            meta: modificationDate(dir.appendingPathComponent("meta.json")),
            summary: modificationDate(dir.appendingPathComponent("summary.md")),
            transcript: modificationDate(dir.appendingPathComponent("transcript.txt")),
        )
    }

    private static func modificationDate(_ url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    private static func buildEntry(for dir: URL, fingerprint: Fingerprint) throws -> Entry {
        try Task.checkCancellation()
        let meta = SessionManager.readMeta(dir)
        // Speaker names count as people of the meeting: a search for one finds it.
        let participants = (meta["participants"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
            + SpeakerNames(meta: meta).byLabel.values.sorted()
        let notes = meta["notes"] as? String ?? ""
        try Task.checkCancellation()
        let summary = readText(dir.appendingPathComponent("summary.md"))
        try Task.checkCancellation()
        let transcript = readText(dir.appendingPathComponent("transcript.txt"))

        var fields = [FieldText](repeating: .empty, count: HistorySearchField.allCases.count)
        fields[HistorySearchField.participants.rawValue] = FieldText(lines: participants)
        fields[HistorySearchField.notes.rawValue] = FieldText(lines: lines(of: notes))
        fields[HistorySearchField.summary.rawValue] = FieldText(lines: lines(of: summary))
        fields[HistorySearchField.transcript.rawValue] = FieldText(lines: transcriptTexts(transcript))
        return Entry(fingerprint: fingerprint, fields: fields)
    }

    private static func readText(_ url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            logger.error("read failed: \(url.lastPathComponent, privacy: .public): \(error.localizedDescription)")
            return ""
        }
    }

    private static func lines(of text: String) -> [String] {
        text.components(separatedBy: .newlines).filter { !$0.allSatisfy(\.isWhitespace) }
    }

    /// The text the transcript tab shows and its find bar searches: one entry
    /// per parsed segment, without timestamp, speaker label or hidden tokens
    /// such as `<|transcribe|>`. Same parser as the view, so a hit always
    /// has a match in the tab.
    static func transcriptTexts(_ transcript: String) -> [String] {
        TranscriptFormatter.parse(transcript)
            .map { $0.text.components(separatedBy: .newlines).joined(separator: " ") }
            .filter { !$0.allSatisfy(\.isWhitespace) }
    }
}

private extension String {
    /// Keeps the text right after a leading ellipsis free of a dangling space.
    func trimmingLeadingSpace(afterEllipsis: Bool) -> String {
        afterEllipsis ? String(drop(while: \.isWhitespace)) : self
    }
}
