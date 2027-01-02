import Darwin
import Foundation
import Testing
@testable import TranscribeerApp
import TranscribeerSessions

/// Timing of the History list on fake session folders. Off by default:
/// run with `TRANSCRIBEER_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter HistoryListBenchmark`.
/// `TRANSCRIBEER_BENCH_SIZES=200,1000` picks the folder counts.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TRANSCRIBEER_BENCH"] == "1"))
struct HistoryListBenchmark {
    @Test func table() throws {
        let sizes = (ProcessInfo.processInfo.environment["TRANSCRIBEER_BENCH_SIZES"] ?? "200,1000,3000")
            .split(separator: ",").compactMap { Int($0) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("tone.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try AudioFixtures.writeTone(to: audio, seconds: 5)
        // Load AVFoundation once, so the first size does not pay for it.
        _ = SessionFiles.audioDurationSeconds(of: audio)

        var lines = ["| Part | " + sizes.map { "\($0)" }.joined(separator: " | ") + " |"]
        lines.append("|---|" + sizes.map { _ in "---:" }.joined(separator: "|") + "|")
        var rows: [String: [String]] = [:]
        var order: [String] = []
        func add(_ name: String, _ value: String) {
            if rows[name] == nil { order.append(name) }
            rows[name, default: []].append(value)
        }

        for size in sizes {
            let dir = root.appendingPathComponent("s\(size)")
            try BenchSessions.make(count: size, in: dir, audio: audio)
            let path = dir.path
            let rules = TagRules()
            for (name, value) in Self.measure(sessionsDir: path, rules: rules) { add(name, value) }
        }
        for name in order { lines.append("| \(name) | " + (rows[name] ?? []).joined(separator: " | ") + " |") }
        let table = lines.joined(separator: "\n")
        print("\n" + table + "\n")
        if let out = ProcessInfo.processInfo.environment["TRANSCRIBEER_BENCH_OUT"] {
            try table.write(toFile: out, atomically: true, encoding: .utf8)
        }
    }

    /// Each part of a History refresh, in milliseconds (best of 3 for warm).
    static func measure(sessionsDir: String, rules: TagRules) -> [(String, String)] {
        var result: [(String, String)] = []
        let dirs = SessionFolders.list(URL(fileURLWithPath: sessionsDir))

        let memBefore = footprint()
        let (cold, sessions) = time { SessionManager.listSessions(sessionsDir: sessionsDir) }
        let memAfter = footprint()
        result.append(("listSessions, cold (ms)", ms(cold)))
        let warm = best { _ = SessionManager.listSessions(sessionsDir: sessionsDir) }
        result.append(("listSessions, warm (ms)", ms(warm)))
        result.append(("applyTagRules, all (ms)", ms(best {
            SessionManager.applyTagRules(sessionsDir: sessionsDir, rules: rules)
        })))
        result.append(("- read meta.json (ms)", ms(best { for dir in dirs { _ = SessionFiles.readMeta(dir) } })))
        result.append(("- audio length (ms)", ms(best {
            for dir in dirs { _ = SessionFiles.audioDurationSeconds(in: dir) }
        })))
        result.append(("- one folder listing each (ms)", ms(best {
            for dir in dirs { _ = SessionFolders.stamp(of: dir) }
        })))
        result.append(("Rows memory (MB)", String(format: "%.1f", Double(memAfter - memBefore) / 1_048_576)))

        // Work done in `HistoryView.body` on each redraw.
        let filter = HistoryFilter()
        let meetings = sessions.map(\.people)
        result.append(("people book (ms)", ms(best { _ = PeopleBook(meetings: meetings) })))
        let book = PeopleBook(meetings: meetings)
        let query = "Plan"
        result.append(("body: filter + search (ms)", ms(best {
            _ = sessions.filter { session in
                filter.matches(session, book: book)
                    && SessionSearch.matches(name: session.name, query: query, tags: session.tags)
            }
        })))
        result.append(("body: groups (ms)", ms(best { _ = SessionGrouper.group(sessions, now: Date()) })))
        result.append(("body: all tags (ms)", ms(best { _ = TagCatalog.allTags(sessions: sessions.map(\.tags)) })))
        result.append(("body: people (ms)", ms(best { _ = filter.peopleOptions(book, limit: 12) })))
        extraMeasures(sessionsDir: sessionsDir, rules: rules, into: &result)
        return result
    }

    // MARK: - Helpers

    static func time<T>(_ work: () -> T) -> (Double, T) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = work()
        return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000, value)
    }

    static func best(_ work: () -> Void) -> Double {
        (0..<3).map { _ in time(work).0 }.min() ?? 0
    }

    static func ms(_ value: Double) -> String { String(format: "%.1f", value) }

    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        let words = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        return status == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }
}

/// Fake session folders with neutral sample text.
enum BenchSessions {
    static let people = (1...40).map { "Person \($0)" }
    static let topics = ["Plan review", "Weekly sync", "Design talk", "Budget check", "Team lunch", "Road map"]

    static func make(count: Int, in dir: URL, audio: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let transcript = (0..<30).map { index in
            "[\(index / 60):\(String(format: "%02d", index % 60)) -> 0:\(String(format: "%02d", index + 1))] "
                + "Speaker \(index % 3 + 1): We talk about item \(index) of the list and what comes next."
        }.joined(separator: "\n")
        let summary = "## Summary\n\nThe team looked at the list and agreed on next steps.\n\n- Item one\n- Item two\n"
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        for index in 0..<count {
            let folder = dir.appendingPathComponent(String(format: "2026-01-01-%05d", index))
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let participants = (0..<3).map { offset in
                ["name": people[(index + offset * 7) % people.count]]
            }
            let meta: [String: Any] = [
                "name": "\(topics[index % topics.count]) \(index)",
                "startedAt": SessionFiles.isoFormatter.string(from: start.addingTimeInterval(Double(index) * 3600)),
                "language": index.isMultiple(of: 2) ? "en" : "he",
                "tags": index.isMultiple(of: 5) ? ["interview"] : ["planning", "team"],
                "participants": participants,
            ]
            let data = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: folder.appendingPathComponent("meta.json"))
            let transcriptURL = folder.appendingPathComponent("transcript.txt")
            try transcript.write(to: transcriptURL, atomically: false, encoding: .utf8)
            if !index.isMultiple(of: 3) {
                try summary.write(to: folder.appendingPathComponent("summary.md"), atomically: false, encoding: .utf8)
            }
            if index.isMultiple(of: 2) {
                try "A short talk about the plan.".write(
                    to: folder.appendingPathComponent("description.txt"), atomically: false, encoding: .utf8,
                )
            }
            try fileManager.copyItem(at: audio, to: folder.appendingPathComponent("audio.m4a"))
        }
    }
}

extension HistoryListBenchmark {
    /// The new design: a fresh cache (cold), then an unchanged folder set
    /// (warm), one changed folder, and the memo on a redraw.
    static func extraMeasures(sessionsDir: String, rules: TagRules, into result: inout [(String, String)]) {
        let cache = SessionListCache()
        let (cold, listing) = time { cache.load(sessionsDir: sessionsDir, rules: rules) }
        result.append(("cache load, cold, off main (ms)", ms(cold)))
        let warm = best { _ = cache.load(sessionsDir: sessionsDir, rules: rules) }
        result.append(("cache load, warm, off main (ms)", ms(warm)))
        let dir = listing.sessions[listing.sessions.count / 2].path
        result.append(("one row after an edit, main (ms)", ms(best {
            SessionManager.setName(dir, "Edited \(UUID().uuidString.prefix(4))")
            _ = cache.row(dir)
        })))
        let sessions = listing.sessions
        let memo = HistorySidebarMemo()
        var revision = 0
        func input(_ query: String = "") -> HistorySidebarLists.Input {
.init(
                sessionsRevision: revision,
                filter: HistoryFilter(),
                query: query,
                searchedQuery: query,
                hitsRevision: 0,
                rules: rules,
                today: Calendar.current.startOfDay(for: Date()),
            )
        }
        result.append(("sidebar lists, new rows, main (ms)", ms(best {
            revision += 1
            _ = memo.lists(for: input(), sessions: sessions, contentHits: [:])
        })))
        result.append(("sidebar lists, one key typed, main (ms)", ms(best {
            _ = memo.lists(for: input("Pla\(UUID().uuidString.prefix(2))"), sessions: sessions, contentHits: [:])
        })))
        result.append(("sidebar lists, redraw, main (ms)", ms(best {
            _ = memo.lists(for: input("Plan"), sessions: sessions, contentHits: [:])
        })))
        var rows = HistoryRows()
        rows.apply(sessions)
        result.append(("one row into the list, main (ms)", ms(best { rows.replaceRows([dir], cache: cache) })))
    }
}
