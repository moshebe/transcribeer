import Foundation

/// The rows of the History sidebar, and the counts that keep a slow full read
/// from putting back an old row.
///
/// A full read runs off the main thread (`SessionListCache.load`). An edit
/// updates its own rows at once (`replaceRows`). A full read that started
/// before such an edit may hold the old row, so it is read again; a read that
/// a newer read passed is dropped.
struct HistoryRows {
    private(set) var sessions: [Session] = []
    /// Bumped each time the rows change, or `touch()` is called.
    private(set) var revision = 0
    /// `false` until the first full read ends.
    private(set) var loaded = false
    private var reads = 0
    private var edits = 0

    struct ReadToken: Sendable {
        fileprivate let read: Int
        fileprivate let edits: Int
    }

    enum ReadOutcome: Equatable {
        case apply
        /// A newer read runs and shows the newer state.
        case drop
        /// A row changed during this read.
        case readAgain
    }

    mutating func startRead() -> ReadToken {
        reads += 1
        return ReadToken(read: reads, edits: edits)
    }

    func outcome(of token: ReadToken) -> ReadOutcome {
        guard token.read == reads else { return .drop }
        return token.edits == edits ? .apply : .readAgain
    }

    /// Show the rows of a full read. The rows of `changed` (folders the caller
    /// just wrote) are read again.
    mutating func apply(_ rows: [Session], changed: [URL] = [], cache: SessionListCache = .shared) {
        set(changed.isEmpty ? rows : Self.replacing(changed, in: rows, cache: cache))
        loaded = true
    }

    /// Read only the rows of `dirs` again. A folder that is gone leaves the list.
    mutating func replaceRows(_ dirs: [URL], cache: SessionListCache = .shared) {
        guard !dirs.isEmpty else { return }
        edits += 1
        set(Self.replacing(dirs, in: sessions, cache: cache))
    }

    /// Something the rows do not show changed (notes): an open search runs again.
    mutating func touch() {
        revision += 1
    }

    private mutating func set(_ rows: [Session]) {
        sessions = rows
        revision += 1
    }

    private static func replacing(_ dirs: [URL], in rows: [Session], cache: SessionListCache) -> [Session] {
        let paths = Set(dirs.map(\.path))
        var result = rows.filter { !paths.contains($0.id) }
        // Insert in place: the rows are in order, so no full sort is needed.
        for row in dirs.compactMap({ cache.row($0) }) {
            let index = result.firstIndex { SessionListCache.isBefore(row, $0) } ?? result.count
            result.insert(row, at: index)
        }
        return result
    }
}
