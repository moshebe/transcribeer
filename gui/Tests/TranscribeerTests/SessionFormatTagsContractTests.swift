import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Contract tests for the tag keys in `meta.json` (`tags`, `tag_sources`,
/// `removed_tags`), pinned in `tests/e2e/sessions/v0.4-tags`.
@MainActor
struct SessionFormatTagsContractTests {
    static let tagged = "v0.4-tags"

    @Test("A v0.4 session reads its tags, their sources, removed tags and people")
    func taggedSessionLoads() throws {
        let session = try SessionFormatContractTests.copySession(Self.tagged)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let row = SessionManager.sessionRow(session)
        #expect(row.name == "Noa / Alex weekly")
        #expect(row.tags == ["1:1", "hiring"])
        #expect(row.people == [PersonRef(name: "Noa Peretz"), PersonRef(name: "Noa Peretz", email: "noa@example.com")])

        let tags = SessionManager.sessionDetail(session).tags
        #expect(tags.source(of: "1:1") == .rule)
        #expect(tags.source(of: "hiring") == .user)
        #expect(tags.removed == ["Team sync"])
    }

    @Test("The MCP server's reader (SessionStore) reads tags and people as the app does", arguments: [
        tagged, SessionFormatContractTests.current, SessionFormatContractTests.python,
    ])
    func sessionStoreMatchesApp(name: String) throws {
        let session = try SessionFormatContractTests.copySession(name)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let record = try SessionStore(root: session.deletingLastPathComponent()).session(id: name)
        #expect(record.tags == SessionManager.sessionDetail(session).tags)
        #expect(record.tags.tags == SessionManager.sessionRow(session).tags)
        #expect(record.people == SessionManager.sessionRow(session).people)
    }

    @Test("Python-era tags stay the user's tags, and a rule does not drop them")
    func pythonTagsStay() throws {
        let session = try SessionFormatContractTests.copySession(SessionFormatContractTests.python)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        SessionManager.applyTagRules(session, rules: TagRules())
        let tags = SessionManager.tags(session)
        #expect(tags.tags.first == "weekly")
        #expect(tags.source(of: "weekly") == .user)
    }

    @Test("The rules keep the pinned v0.4 tags as they are")
    func rulesKeepPinnedTags() throws {
        let session = try SessionFormatContractTests.copySession(Self.tagged)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let before = try SessionFormatContractTests.json(session.appendingPathComponent("meta.json"))

        #expect(!SessionManager.applyTagRules(session, rules: TagRules()))
        let after = try SessionFormatContractTests.json(session.appendingPathComponent("meta.json"))
        #expect(after == before)
    }

    @Test("The tag writers produce the pinned v0.4 keys")
    func writersMatchPinnedTags() throws {
        let pinned = try SessionFormatContractTests.json(
            E2EPaths.sessions.appendingPathComponent(Self.tagged).appendingPathComponent("meta.json"),
        )
        let session = try SessionFormatContractTests.copySession(Self.tagged)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        // Start with no tag keys, then tag as the app does.
        var meta = SessionManager.readMeta(session)
        for key in [SessionTags.tagsKey, SessionTags.sourcesKey, SessionTags.removedKey] {
            meta.removeValue(forKey: key)
        }
        SessionManager.writeMeta(session, meta)
        SessionManager.applyTagRules(session, rules: TagRules())
        SessionManager.addTag("hiring", to: [session])
        SessionManager.removeTag("Team sync", from: [session])

        let written = try SessionFormatContractTests.json(session.appendingPathComponent("meta.json"))
        for key in [SessionTags.tagsKey, SessionTags.sourcesKey, SessionTags.removedKey] {
            #expect(written[key] as? NSObject == pinned[key] as? NSObject, "\(key)")
        }
        #expect(written == pinned)
    }
}
