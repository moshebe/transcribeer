import Foundation
import Testing
import TranscribeerCore
@testable import TranscribeerApp

@Suite("HistorySearchService")
struct HistorySearchServiceTests {
    // MARK: - Fixtures

    /// Temporary sessions directory, removed when the value is discarded by the test.
    private struct Sandbox {
        let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("history-search-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func session(
            _ id: String,
            notes: String? = nil,
            participants: [String] = [],
            summary: String? = nil,
            transcript: String? = nil,
        ) throws -> HistorySearchTarget {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var meta: [String: Any] = ["name": id]
            if let notes { meta["notes"] = notes }
            meta["participants"] = participants.map { name in
                [
                    "name": name,
                    "firstSeenAt": "2026-01-01T10:00:00Z",
                    "lastSeenAt": "2026-01-01T10:30:00Z",
                ]
            }
            let data = try JSONSerialization.data(withJSONObject: meta)
            try data.write(to: dir.appendingPathComponent("meta.json"))
            if let summary {
                try summary.write(to: dir.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
            }
            if let transcript {
                let url = dir.appendingPathComponent("transcript.txt")
                try transcript.write(to: url, atomically: true, encoding: .utf8)
            }
            return HistorySearchTarget(id: dir.path, path: dir)
        }

        /// Rewrites a file and pins its modification date, so tests need no sleeps.
        func rewrite(_ target: HistorySearchTarget, file: String, text: String, modified: Date) throws {
            let url = target.path.appendingPathComponent(file)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    private func withSandbox(_ body: (Sandbox) async throws -> Void) async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try await body(sandbox)
    }

    // MARK: - Matching

    @Test
    func titleMatchIsCaseAndDiacriticInsensitive() {
        #expect(HistorySearchService.matchesTitle("Café Planning", query: "cafe"))
        #expect(HistorySearchService.matchesTitle("Weekly Sync", query: "  WEEKLY "))
        #expect(!HistorySearchService.matchesTitle("Weekly Sync", query: "daily"))
        #expect(!HistorySearchService.matchesTitle("Weekly Sync", query: "   "))
    }

    @Test
    func transcriptMatch() async throws {
        try await withSandbox { sandbox in
            let hit = try sandbox.session("a", transcript: "[00:00 -> 00:04] You: we ship the Budget on Friday")
            let miss = try sandbox.session("b", transcript: "[00:00 -> 00:04] You: nothing relevant")
            let hits = try await HistorySearchService().search(query: "budget", in: [hit, miss])
            #expect(hits.keys.sorted() == [hit.id])
            #expect(hits[hit.id]?.field == .transcript)
            #expect(hits[hit.id]?.snippet.match == "Budget")
        }
    }

    @Test
    func transcriptTimestampsAreNotSearchable() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", transcript: "[01:12 -> 01:15] You: hello")
            let hits = try await HistorySearchService().search(query: "01:12", in: [target])
            #expect(hits.isEmpty)
        }
    }

    @Test
    func summaryMatchStripsMarkdownMarker() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", summary: "# Title\n\n- Decided to migrate the database")
            let hit = try #require(try await HistorySearchService().search(query: "MIGRATE", in: [target])[target.id])
            #expect(hit.field == .summary)
            #expect(hit.snippet.plainText == "Decided to migrate the database")
        }
    }

    @Test
    func notesAndParticipantsMatch() async throws {
        try await withSandbox { sandbox in
            let notes = try sandbox.session("a", notes: "Follow up with legal")
            let people = try sandbox.session("b", participants: ["Dana Levi", "Omer"])
            let hits = try await HistorySearchService().search(query: "legal", in: [notes, people])
            #expect(hits[notes.id]?.field == .notes)
            let byPerson = try await HistorySearchService().search(query: "dana", in: [notes, people])
            #expect(byPerson[people.id]?.field == .participants)
            #expect(byPerson[notes.id] == nil)
        }
    }

    @Test
    func hebrewMatchIncludingNiqqud() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session(
                "a",
                summary: "סיכום: נקבע תקציב לרבעון הבא",
                transcript: "[00:00 -> 00:04] אתה: בּוֹקֶר טוֹב לכולם",
            )
            let service = HistorySearchService()
            let summaryHit = try await service.search(query: "תקציב", in: [target])
            #expect(summaryHit[target.id]?.field == .summary)
            // Query without vowel marks finds text that has them.
            let niqqud = try await service.search(query: "בוקר", in: [target])
            #expect(niqqud[target.id]?.field == .transcript)
            #expect(niqqud[target.id]?.snippet.match == "בּוֹקֶר")
        }
    }

    @Test
    func diacriticsAreIgnoredInBothDirections() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", transcript: "[00:00 -> 00:04] Me: let us meet at the Café")
            let service = HistorySearchService()
            #expect(try await service.search(query: "cafe", in: [target])[target.id] != nil)
            #expect(try await service.search(query: "CAFÉ", in: [target])[target.id] != nil)
        }
    }

    @Test
    func emptyQueryFindsNothing() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", transcript: "hello")
            #expect(try await HistorySearchService().search(query: "  ", in: [target]).isEmpty)
        }
    }

    // MARK: - Snippet

    @Test
    func snippetIsBoundedAndKeepsMatch() async throws {
        try await withSandbox { sandbox in
            let long = String(repeating: "alpha ", count: 200) + "NEEDLE " + String(repeating: "omega ", count: 200)
            let target = try sandbox.session("a", transcript: "[00:00 -> 00:04] You: \(long)")
            let service = HistorySearchService(limits: .init(before: 20, after: 30))
            let snippet = try #require(try await service.search(query: "needle", in: [target])[target.id]?.snippet)
            #expect(snippet.match == "NEEDLE")
            #expect(!snippet.plainText.contains("\n"))
            // before + match + after + two ellipses
            #expect(snippet.plainText.count <= 20 + 6 + 30 + 2)
            #expect(snippet.prefix.hasPrefix("\u{2026}"))
            #expect(snippet.suffix.hasSuffix("\u{2026}"))
        }
    }

    @Test
    func shortLineHasNoEllipsis() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", notes: "buy milk")
            let hits = try await HistorySearchService().search(query: "milk", in: [target])
            let snippet = try #require(hits[target.id]?.snippet)
            #expect(snippet == HistorySearchSnippet(prefix: "buy ", match: "milk", suffix: ""))
        }
    }

    @Test("A snippet that is cut starts at a word")
    func cutSnippetStartsAtAWord() async throws {
        try await withSandbox { sandbox in
            let line = "The whole team decided to wait with the new office"
            let target = try sandbox.session("a", notes: line)
            let hits = try await HistorySearchService().search(query: "office", in: [target])
            let prefix = try #require(hits[target.id]?.snippet.prefix)
            let words = prefix.dropFirst().split(separator: " ")
            #expect(prefix.hasPrefix("\u{2026}"))
            #expect(words.allSatisfy { line.split(separator: " ").contains($0) })
        }
    }

    // MARK: - Cache

    @Test
    func unchangedSessionIsNotReadAgain() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", transcript: "hello world")
            let service = HistorySearchService()
            _ = try await service.search(query: "hello", in: [target])
            _ = try await service.search(query: "world", in: [target])
            #expect(await service.indexBuildCount == 1)
        }
    }

    @Test
    func changedFileInvalidatesCache() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", transcript: "hello world")
            let service = HistorySearchService()
            #expect(try await service.search(query: "pineapple", in: [target]).isEmpty)

            try sandbox.rewrite(
                target,
                file: "transcript.txt",
                text: "[00:00 -> 00:04] You: hello pineapple",
                modified: Date().addingTimeInterval(120),
            )
            #expect(try await service.search(query: "pineapple", in: [target])[target.id] != nil)
            #expect(await service.indexBuildCount == 2)
        }
    }

    @Test
    func changedSummaryAndMetaInvalidateCache() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session("a", summary: "old", transcript: "t")
            let service = HistorySearchService()
            _ = try await service.search(query: "x", in: [target])
            try sandbox.rewrite(target, file: "summary.md", text: "fresh kiwi", modified: Date().addingTimeInterval(60))
            #expect(try await service.search(query: "kiwi", in: [target])[target.id]?.field == .summary)

            try sandbox.rewrite(
                target,
                file: "meta.json",
                text: "{\"notes\":\"mango\"}",
                modified: Date().addingTimeInterval(180),
            )
            #expect(try await service.search(query: "mango", in: [target])[target.id]?.field == .notes)
        }
    }

    @Test
    func removedSessionsLeaveTheIndex() async throws {
        try await withSandbox { sandbox in
            let one = try sandbox.session("a", transcript: "hello")
            let two = try sandbox.session("b", transcript: "hello")
            let service = HistorySearchService()
            _ = try await service.search(query: "hello", in: [one, two])
            _ = try await service.search(query: "hello", in: [one])
            _ = try await service.search(query: "hello", in: [one, two])
            // `two` was dropped, so it is read a second time.
            #expect(await service.indexBuildCount == 3)
        }
    }

    @Test
    func hiddenTokensAndSpeakerLabelsAreNotIndexed() async throws {
        try await withSandbox { sandbox in
            let target = try sandbox.session(
                "a",
                transcript: "[00:00 -> 00:04] Speaker 1: <|he|><|transcribe|> hello there",
            )
            let service = HistorySearchService()
            #expect(try await service.search(query: "transcribe", in: [target]).isEmpty)
            #expect(try await service.search(query: "Speaker", in: [target]).isEmpty)
            let hit = try #require(try await service.search(query: "hello", in: [target])[target.id])
            #expect(hit.snippet.plainText == "hello there")
        }
    }

    /// Everything the transcript tab can find must be found by History, and
    /// the other way round, on the Python-era pinned session.
    @Test
    func pinnedPythonSessionMatchesWhatTheTranscriptTabShows() async throws {
        let pinned = E2EPaths.sessions.appendingPathComponent("v0.1-python", isDirectory: true)
        let text = try String(contentsOf: pinned.appendingPathComponent("transcript.txt"), encoding: .utf8)
        let target = HistorySearchTarget(id: pinned.path, path: pinned)
        let service = HistorySearchService()
        let shown = TranscriptFormatter.parse(text).map(\.text).joined(separator: " ")
        #expect(!shown.contains("<|"))
        for query in ["בוקר", "נתחיל עם", "כן"] {
            #expect(TextMatcher.count(of: query, in: shown) > 0)
            #expect(try await service.search(query: query, in: [target])[target.id]?.field == .transcript)
        }
        for hidden in ["transcribe", "<|he|>"] {
            #expect(try await service.search(query: hidden, in: [target]).isEmpty)
        }
    }

    // MARK: - Cancel

    @Test
    func cancelledSearchThrowsCancellation() async throws {
        try await withSandbox { sandbox in
            let targets = try (0..<20).map { try sandbox.session("s\($0)", transcript: "hello \($0)") }
            let service = HistorySearchService()
            let task = Task { () -> Result<[String: HistorySearchHit], Error> in
                // Cancelled before the first await completes.
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    return .success(try await service.search(query: "hello", in: targets))
                } catch {
                    return .failure(error)
                }
            }
            let result = await task.value
            guard case let .failure(error) = result else {
                Issue.record("search should have been cancelled")
                return
            }
            #expect(error is CancellationError)
            // No session was indexed after the cancel.
            #expect(await service.indexBuildCount == 0)
        }
    }

    // MARK: - Performance guard

    @Test
    func manySessionsBuildOnceAndStayWithinGenerousBudget() async throws {
        try await withSandbox { sandbox in
            let line = "[00:00 -> 00:04] You: the quarterly roadmap review covers hiring and infrastructure costs\n"
            let body = String(repeating: line, count: 300)
            let targets = try (0..<60).map { index in
                try sandbox.session(
                    "s\(index)",
                    summary: "- summary \(index)",
                    transcript: index == 59 ? body + "[09:00 -> 09:04] You: zebracrossing\n" : body,
                )
            }
            let service = HistorySearchService()

            let start = ContinuousClock.now
            let hits = try await service.search(query: "zebracrossing", in: targets)
            let coldTime = ContinuousClock.now - start
            #expect(hits.keys.sorted() == [targets[59].id])

            let warmStart = ContinuousClock.now
            _ = try await service.search(query: "roadmap", in: targets)
            let warmTime = ContinuousClock.now - warmStart

            #expect(await service.indexBuildCount == 60)
            // Light on purpose: it proves the cache (one build per session, none
            // on the second query). The time bound only catches a search that
            // never ends: on a busy runner the cold search alone took a minute.
            #expect(coldTime < .seconds(600))
            #expect(warmTime < .seconds(600))
        }
    }
}
