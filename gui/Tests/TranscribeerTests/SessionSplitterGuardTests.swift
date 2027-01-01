import CaptureCore
import Foundation
import Testing
import enum TranscribeerCore.SourceAudioFiles
import TranscribeerSessions
@testable import TranscribeerApp

/// A split that must not run leaves the meeting as it was, and the sessions
/// that an older version split keep their audio but do not use it.
@MainActor
@Suite(.serialized)
struct SessionSplitterGuardTests {
    // MARK: - No split while a job runs (finding 2)

    @Test("No split while a job runs on the meeting")
    func refusesWhileInUse() async throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try snapshot(session)

        await #expect(throws: SessionSplitter.SplitError.self) {
            _ = try await SessionSplitter.split(
                session: session, at: 4, sessionsDir: root.path, exportFormats: [], isInUse: { true },
            )
        }

        #expect(try snapshot(session) == before)
        #expect(try folders(root) == [session.lastPathComponent])
    }

    @Test("A job that starts during the cut stops the split before any file changes")
    func refusesWhenAJobStartsDuringTheCut() async throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try snapshot(session)
        var checks = 0

        await #expect {
            _ = try await SessionSplitter.split(
                session: session,
                at: 4,
                sessionsDir: root.path,
                exportFormats: [],
                isInUse: {
                    checks += 1
                    return checks > 1
                },
            )
        } throws: { error in
            (error as? SessionSplitter.SplitError)?.errorDescription?.contains("job") == true
        }

        #expect(checks == 2, "checked before the cut and again before the swap")
        #expect(try snapshot(session) == before)
        #expect(try folders(root) == [session.lastPathComponent])
    }

    @Test("A second split of the same meeting waits for the first one")
    func refusesASecondSplit() async throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        var second: (any Error)?
        var nested: Task<Void, Never>?
        _ = try await SessionSplitter.split(
            session: session,
            at: 4,
            sessionsDir: root.path,
            exportFormats: [],
            isInUse: {
                if nested == nil {
                    nested = Task { @MainActor in
                        do {
                            _ = try await SessionSplitter.split(
                                session: session, at: 2, sessionsDir: root.path, exportFormats: [],
                            )
                        } catch { second = error }
                    }
                }
                return false
            },
        )
        await nested?.value
        #expect((second as? SessionSplitter.SplitError)?.errorDescription?.contains("job") == true)
        #expect(try folders(root).count == 2)
    }

    @Test("Work folders of a split that a crash stopped are removed at launch; the meeting stays")
    func removesLeftovers() throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try snapshot(session)
        for name in [".split-1", ".result-1"] {
            let dir = session.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: dir.appendingPathComponent("part"))
        }
        SessionSplitter.removeLeftovers(sessionsDir: root.path)
        let manager = FileManager.default
        #expect(!manager.fileExists(atPath: session.appendingPathComponent(".split-1").path))
        #expect(manager.fileExists(atPath: session.appendingPathComponent(".result-1").path), "can hold an original")
        try manager.removeItem(at: session.appendingPathComponent(".result-1"))
        #expect(try snapshot(session) == before)
    }

    @Test("Each half gets the topics, decisions and tasks of its own time; nothing tells about the other half")
    func splitsTheOutline() async throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = "[00:00 -> 00:03] You: first part\n[00:05 -> 00:07] You: second part\n"
        try transcript.write(to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        let outline = SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "ollama",
            model: "m",
            transcriptSHA256: SessionOutline.sha256(Data(transcript.utf8)),
            topics: [.init(title: "First", startSeconds: 0, endSeconds: 6), .init(title: "Second", startSeconds: 5)],
            decisions: [.init(text: "Second decision", startSeconds: 6)],
            actionItems: [.init(text: "First task", startSeconds: 2)],
            keywords: ["second"],
            suggestedTags: ["Customer"],
        )
        try outline.jsonData().write(to: session.appendingPathComponent("outline.json"))

        let second = try await SessionSplitter.split(
            session: session, at: 4, sessionsDir: root.path, exportFormats: [],
        )

        let left = try #require(SessionOutline.load(folder: session))
        #expect(left.status == .fresh)
        #expect(left.outline.topics == [.init(title: "First", startSeconds: 0, endSeconds: 4)])
        #expect(left.outline.decisions.isEmpty)
        #expect(left.outline.actionItems.map(\.text) == ["First task"])
        #expect(left.outline.keywords.isEmpty)
        let right = try #require(SessionOutline.load(folder: second))
        #expect(right.status == .fresh)
        #expect(right.outline.topics == [.init(title: "Second", startSeconds: 1)])
        #expect(right.outline.decisions.map(\.startSeconds) == [2])
        #expect(right.outline.actionItems.isEmpty)
    }

    // MARK: - Disk space

    @Test("Not enough free space: no split, and the message says how much is needed")
    func refusesWithoutSpace() async throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try snapshot(session)

        await #expect {
            _ = try await SessionSplitter.split(
                session: session, at: 4, sessionsDir: root.path, exportFormats: [], freeSpace: { _ in 1_000 },
            )
        } throws: { error in
            (error as? SessionSplitter.SplitError)?.errorDescription?.contains("disk space") == true
        }

        #expect(try snapshot(session) == before)
        #expect(try folders(root) == [session.lastPathComponent])
    }

    // MARK: - Cut points

    @Test("The system audio is cut at its measured rate when it drifts")
    func sysCutFollowsDrift() {
        let timing = TimingMetadata(
            micStartEpoch: 100, sysStartEpoch: 101, sysDeclaredSampleRate: 48_000, sysEffectiveSampleRate: 44_100,
        )
        let rate = SessionSplitter.sysFileRate(timing)
        #expect(rate == 44_100.0 / 48_000.0)
        let cut = SessionSplitter.sourceCut(
            name: "audio.sys.caf", fileSeconds: 50, splitTime: 11, offset: 1, fileRate: rate,
        )
        #expect(cut.first == 0..<(10 * rate))
        #expect(cut.second == (10 * rate)..<50)
        let small = TimingMetadata(sysDeclaredSampleRate: 48_000, sysEffectiveSampleRate: 47_990)
        #expect(SessionSplitter.sysFileRate(small) == 1, "a small difference is normal")
    }

    @Test("A source that ended before the split stays whole in the first half")
    func sourceEndedBeforeSplit() {
        let cut = SessionSplitter.sourceCut(name: "audio.mic.m4a", fileSeconds: 3, splitTime: 5, offset: 0)
        #expect(cut.first == 0..<3)
        #expect(cut.second == nil)
    }

    // MARK: - Meetings split by an older version

    @Test("Recordings longer than audio.m4a and no timing.json: transcription and Fix Speakers use audio.m4a")
    func oldSplitUsesMixedAudio() throws {
        let (root, session) = try makeSession(oldSplit: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(SourceAudioFiles.outliveMixedAudio(in: session))
        #expect(SourceAudioFiles.preferredURL(in: session, source: .mic) == nil)
        #expect(SourceAudioFiles.preferredURL(in: session, source: .sys) == nil)
        #expect(SessionManager.speakerFixAudio(session)?.lastPathComponent == "audio.m4a")
        #expect(FileManager.default.fileExists(atPath: session.appendingPathComponent("audio.mic.m4a").path),
                "the user's audio is kept")

        try TimingMetadata(micStartEpoch: 1, sysStartEpoch: 1).write(to: session.appendingPathComponent("timing.json"))
        #expect(!SourceAudioFiles.outliveMixedAudio(in: session), "a session with timing.json is a real recording")
        #expect(SourceAudioFiles.preferredURL(in: session, source: .mic) != nil)
    }

    @Test("A normal session keeps using its recordings")
    func normalSessionUsesSources() throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!SourceAudioFiles.outliveMixedAudio(in: session))
        #expect(SessionManager.speakerFixAudio(session)?.lastPathComponent == "audio.mic.m4a")
    }

    @Test("A split of a meeting split by an older version leaves its old recordings as they are")
    func resplitKeepsOldRecordings() async throws {
        let (root, session) = try makeSession(oldSplit: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = try Data(contentsOf: session.appendingPathComponent("audio.mic.m4a"))

        let second = try await SessionSplitter.split(session: session, at: 2, sessionsDir: root.path, exportFormats: [])

        #expect(try Data(contentsOf: session.appendingPathComponent("audio.mic.m4a")) == mic)
        #expect(SourceAudioFiles.outliveMixedAudio(in: session), "still not used")
        #expect(!FileManager.default.fileExists(atPath: second.appendingPathComponent("audio.mic.m4a").path))
        #expect(!FileManager.default.fileExists(atPath: second.appendingPathComponent("timing.json").path))
    }

    // MARK: - Helpers

    /// A 6 s meeting with 6 s recordings and timing.json, or (`oldSplit`) a
    /// 4 s first half that kept 10 s recordings and lost timing.json.
    func makeSession(oldSplit: Bool = false) throws -> (root: URL, session: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-split-guard-\(UUID().uuidString)", isDirectory: true)
        let session = root.appendingPathComponent("2026-04-01-0900", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try AudioFixtures.writeTone(to: session.appendingPathComponent("audio.m4a"), seconds: oldSplit ? 4 : 6)
        for name in ["audio.mic.m4a", "audio.sys.m4a"] {
            try AudioFixtures.writeTone(to: session.appendingPathComponent(name), seconds: oldSplit ? 10 : 6)
        }
        if !oldSplit {
            try TimingMetadata(micStartEpoch: 1_000, sysStartEpoch: 1_000)
                .write(to: session.appendingPathComponent("timing.json"))
        }
        SessionManager.writeMeta(session, ["name": "Design review"])
        return (root, session)
    }

    private func snapshot(_ dir: URL) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, try Data(contentsOf: dir.appendingPathComponent(name)))
        })
    }

    private func folders(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }
    }
}
