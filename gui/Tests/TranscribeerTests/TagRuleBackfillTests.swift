import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// First start with a long history: the tag rules write `meta.json` of every
/// old meeting they match, on the main thread. The window must not freeze.
@MainActor
@Suite(.serialized)
struct TagRuleBackfillTests {
    /// Longest time the main thread may be busy in one go.
    private static let limit = Duration.milliseconds(100)

    /// Each read moves the clock 1 ms, so one meeting costs about 1 ms, on
    /// any machine. Without the steps, 1,000 meetings would be one step of
    /// about 1,000 ms. A wall clock made this test fail on a busy machine,
    /// where one write alone took 0.7 s.
    private final class TickClock: Clock, @unchecked Sendable {
        struct Instant: InstantProtocol {
            let offset: Duration
            func advanced(by duration: Duration) -> Self { Self(offset: offset + duration) }
            func duration(to other: Self) -> Duration { other.offset - offset }
            static func < (lhs: Self, rhs: Self) -> Bool { lhs.offset < rhs.offset }
        }

        private let lock = NSLock()
        private var elapsed = Duration.zero
        var minimumResolution: Duration { .zero }

        var now: Instant {
            lock.withLock {
                elapsed += .milliseconds(1)
                return Instant(offset: elapsed)
            }
        }

        func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    @Test("Tag rules on 1,000 and 3,000 old meetings keep each main-thread step short", arguments: [1_000, 3_000])
    func stepsStayShort(count: Int) async throws {
        let root = try makeHistory(count: count)
        defer { try? FileManager.default.removeItem(at: root) }
        let rules = TagRules()
        let cache = SessionListCache()
        let listing = cache.load(sessionsDir: root.path, rules: rules)
        #expect(listing.needTagRules.count == count)

        let started = ContinuousClock.now
        let outcome = await TagRuleBackfill.run(
            listing.needTagRules,
            rules: rules,
            skip: { _ in false },
            clock: TickClock(),
        )

        print("tag rules, \(count) meetings: \(ContinuousClock.now - started) in all")
        #expect(outcome.changed.count == count)
        #expect(outcome.longestStep < Self.limit, "longest step \(outcome.longestStep)")
        // The full read after the run shows the tags.
        let after = cache.load(sessionsDir: root.path, rules: rules)
        #expect(after.needTagRules.isEmpty)
        #expect(after.sessions.allSatisfy { $0.tags.contains("Team sync") })
    }

    @Test("A meeting the pipeline uses is skipped")
    func skipsSessionsInUse() async throws {
        let root = try makeHistory(count: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let rules = TagRules()
        let dirs = SessionListCache().load(sessionsDir: root.path, rules: rules).needTagRules
        let busy = try #require(dirs.first)

        let outcome = await TagRuleBackfill.run(dirs, rules: rules, skip: { $0 == busy })

        #expect(Set(outcome.changed) == Set(dirs.dropFirst()))
        #expect(SessionManager.tags(busy).tags.isEmpty)
    }

    @Test("A folder that cannot be written is not reported as changed, so the list does not load again")
    func failedWriteIsNotAChange() async throws {
        let root = try makeHistory(count: 1)
        let rules = TagRules()
        let dir = try #require(SessionListCache().load(sessionsDir: root.path, rules: rules).needTagRules.first)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: root)
        }
        let outcome = await TagRuleBackfill.run([dir], rules: rules, skip: { _ in false })
        #expect(outcome.changed.isEmpty)
    }

    /// `count` old meetings whose title matches the "Team sync" rule.
    private func makeHistory(count: Int) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-tag-backfill-\(UUID().uuidString)", isDirectory: true)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let iso = ISO8601DateFormatter()
        for index in 0..<count {
            let dir = root.appendingPathComponent(String(format: "2025-01-01-%05d", index), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let meta: [String: Any] = [
                "name": "Weekly sync \(index)",
                "startedAt": iso.string(from: start.addingTimeInterval(Double(index) * 3_600)),
            ]
            let data = try JSONSerialization.data(withJSONObject: meta)
            try data.write(to: dir.appendingPathComponent("meta.json"))
        }
        return root
    }
}
