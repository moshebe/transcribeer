import struct CaptureCore.TimingMetadata
import Foundation
import Testing
import struct TranscribeerCore.LabeledSegment
import enum TranscribeerCore.TranscriptFormatter
import TranscribeerSessions
@testable import TranscribeerApp

/// Contract tests for the on-disk session format.
///
/// `tests/e2e/sessions/` holds session folders pinned as earlier versions
/// wrote them. These tests check that the current code still reads them
/// (an old session still loads), and that the current writers still produce
/// the pinned shape (a new session still loads in tools that read the files:
/// the Obsidian plugin, scripts, an older app build).
///
/// If a test here fails after a format change, keep reading the old shape
/// and add a new pinned folder. Do not edit the pinned files to match.
@MainActor
struct SessionFormatContractTests {
    static let current = "v0.3-two-source"
    static let python = "v0.1-python"
    static let outline = "v0.5-outline"
    /// The same meeting with an outline the user edited: `edited_at`, a done
    /// item, items added with no time.
    static let outlineEdited = "v0.6-outline-edited"
    /// A room meeting with `segments.json` and `speaker_names`.
    static let speakers = "v0.4-speakers"

    /// Copy a pinned session into a temporary sessions folder, so tests can
    /// edit it.
    static func copySession(_ name: String) throws -> URL {
        let sessionsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let session = sessionsDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.copyItem(at: E2EPaths.sessions.appendingPathComponent(name), to: session)
        return session
    }

    static func date(_ iso: String) -> Date? {
        SessionManager.isoFormatter.date(from: iso)
    }

    /// A JSON file as a dictionary, with every number as a `Double`, so a
    /// number reads the same from a hand-written file and from the app's.
    /// Pinned numbers are exact in binary (0.0625, not 0.0042): the app's
    /// `JSONSerialization` round trip can change the last digit of others.
    static func json(_ url: URL) throws -> NSDictionary {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try #require(normalized(object) as? NSDictionary)
    }

    private static func normalized(_ value: Any) -> Any {
        switch value {
        case let dict as [String: Any]: dict.mapValues(normalized)
        case let array as [Any]: array.map(normalized)
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.doubleValue
        default: value
        }
    }

    // MARK: - Reading pinned sessions

    @Test("A v0.3 two-source session loads with every field")
    func currentSessionLoads() throws {
        let session = try Self.copySession(Self.current)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let row = SessionManager.sessionRow(session)
        #expect(row.name == "Budget review")
        #expect(!row.isUntitled)
        #expect(row.language == "auto")
        #expect(row.detectedLanguage == "en")
        #expect(row.hasTranscript && row.hasSummary)
        #expect(row.startedAt == Self.date("2026-11-02T10:00:12.500Z"))
        #expect(row.endedAt == Self.date("2026-11-02T10:28:41.250Z"))
        #expect(row.date == row.startedAt)
        #expect(row.snippet.hasPrefix("The team reviewed the next quarter's budget"))

        let detail = SessionManager.sessionDetail(session)
        #expect(detail.notes == "Bring the Q4 numbers.")
        #expect(detail.summary.hasPrefix("## Overview"))
        #expect(detail.canSummarize)
        #expect(detail.participants.map(\.name) == ["Dana Levi", "Alex Kim"])
        #expect(detail.participants.first?.isHost == true)
        #expect(detail.participants.last?.isMe == true)
        let transcription = try #require(detail.transcriptionUsage)
        #expect(transcription.backend == "whisperkit")
        #expect(transcription.model == "openai_whisper-large-v3_turbo")
        #expect(transcription.audioSeconds == 1_709.25)
        #expect(transcription.costUSD == nil)
        let summarization = try #require(detail.summarizationUsage)
        #expect(summarization.inputTokens == 5_200)
        #expect(summarization.outputTokens == 410)
        #expect(summarization.costUSD == 0.0625)

        let event = try #require(SessionManager.readCalendarEvent(session))
        #expect(event.title == "Budget review")
        #expect(event.externalID == "evt-123")
        #expect(event.selfStatus == .accepted)
        #expect(event.attendees.map(\.status) == [.accepted, .tentative])

        let lines = TranscriptFormatter.parse(detail.transcript)
        #expect(lines.map(\.speaker) == ["You", "Them", "You", "Them"])
        #expect(lines.last?.start == 6_005, "minutes past 99 still parse")
    }

    @Test("A v0.3 timing.json gives the stream offsets transcription uses")
    func currentTimingLoads() throws {
        let session = E2EPaths.sessions.appendingPathComponent(Self.current)
        let timing = try TranscriptionService().readTiming(from: session)
        #expect(timing.micStartEpoch == 1_793_613_612.5)
        #expect(timing.sysStartEpoch == 1_793_613_612.75)
    }

    @Test("A Python-era session (name, tags, notes; Speaker N labels) loads")
    func pythonSessionLoads() throws {
        let session = try Self.copySession(Self.python)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let row = SessionManager.sessionRow(session)
        #expect(row.name == "פגישת צוות")
        #expect(row.language == nil)
        #expect(row.startedAt == nil)
        #expect(row.hasTranscript && row.hasSummary)

        let detail = SessionManager.sessionDetail(session)
        #expect(detail.notes == "סיכום שבועי")
        #expect(detail.transcriptionUsage == nil)
        #expect(detail.participants.isEmpty)

        let lines = TranscriptFormatter.parse(detail.transcript)
        #expect(lines.map(\.speaker) == ["Speaker 1", "Speaker 2", "???"])
        #expect(lines.first?.text == "בוקר טוב לכולם.", "Whisper special tokens are stripped")
        #expect(lines[1].text == "בוקר טוב, נתחיל עם הדוח החודשי.", "a wrapped line joins the line above")

        // No timing.json: both streams start together.
        let timing = try TranscriptionService().readTiming(from: session)
        #expect(timing.micStartEpoch == nil && timing.sysStartEpoch == nil)
    }

    @Test(
        "The MCP server's reader (SessionStore) reads a pinned session as the app does",
        arguments: [current, python, speakers, outline, outlineEdited],
    )
    func sessionStoreMatchesApp(name: String) throws {
        let session = try Self.copySession(name)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let row = SessionManager.sessionRow(session)
        let detail = SessionManager.sessionDetail(session)
        let store = SessionStore(root: session.deletingLastPathComponent())
        let record = try store.session(id: name)
        #expect(record.title == row.name)
        #expect(record.isUntitled == row.isUntitled)
        #expect(record.start == row.date)
        #expect(record.end == row.endedAt)
        #expect(record.language == row.language)
        #expect(record.hasTranscript == row.hasTranscript)
        #expect(record.hasSummary == row.hasSummary)
        #expect(record.notes == detail.notes)
        #expect(record.participants == detail.participants)
        #expect(store.summary(of: record) == detail.summary)
        // The MCP server applies the speaker names, as the page does.
        #expect(store.transcript(of: record) == detail.namedTranscript)
        #expect(store.outline(of: record) == detail.outline)
        #expect(store.list().map(\.id) == [name])
    }

    @Test("An edit writes the shape of the pinned edited outline, and the v0.5 outline reads as not edited")
    func editedOutlineShape() throws {
        let session = try Self.copySession(Self.outline)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        let plain = try #require(SessionOutline.load(folder: session))
        #expect(!plain.outline.isEdited)
        #expect(plain.outline.actionItems.allSatisfy { !$0.done && $0.startSeconds != nil })

        let pinned = E2EPaths.sessions.appendingPathComponent(Self.outlineEdited)
            .appendingPathComponent(SessionOutline.fileName)
        let pinnedData = try Data(contentsOf: pinned)
        let pinnedJSON = try #require(try JSONSerialization.jsonObject(with: pinnedData) as? [String: Any])
        try SessionManager.editOutline(in: session, basedOn: plain.outline.createdAt) { outline in
            outline.setDone(true, actionItem: 0, at: Date(timeIntervalSince1970: 1_800_000_000))
            outline.add(.actionItem, .init(text: "Book the support rota meeting", owner: "Maya Stone"))
            return true
        }
        let written = try Data(contentsOf: session.appendingPathComponent(SessionOutline.fileName))
        let json = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        #expect(Set(json.keys) == Set(pinnedJSON.keys), "the same top-level keys as the pinned file")
        #expect(json["version"] as? Int == 1)
        let items = try #require(json["action_items"] as? [[String: Any]])
        let pinnedItems = try #require(pinnedJSON["action_items"] as? [[String: Any]])
        #expect(Set(items[0].keys) == Set(pinnedItems[0].keys))
        #expect(Set(items[2].keys) == Set(pinnedItems[2].keys))
    }

    @Test("History lists both pinned sessions")
    func historyListsPinnedSessions() throws {
        let current = try Self.copySession(Self.current)
        let sessionsDir = current.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: sessionsDir) }
        try FileManager.default.copyItem(
            at: E2EPaths.sessions.appendingPathComponent(Self.python),
            to: sessionsDir.appendingPathComponent(Self.python),
        )

        let names = SessionManager.listSessions(sessionsDir: sessionsDir.path).map(\.name)
        #expect(Set(names) == ["Budget review", "פגישת צוות"])
    }

    @Test("Edits keep meta.json fields the app doesn't know")
    func editsKeepUnknownFields() throws {
        let session = try Self.copySession(Self.python)
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        SessionManager.setNotes(session, "עודכן")
        SessionManager.setLanguage(session, "he")

        let meta = SessionManager.readMeta(session)
        #expect(meta["tags"] as? [String] == ["weekly"])
        #expect(meta["notes"] as? String == "עודכן")
        #expect(meta["name"] as? String == "פגישת צוות")
    }

    // MARK: - Writers keep the pinned shape

    @Test("The current meta.json writers produce the pinned v0.3 meta.json")
    func writersMatchPinnedMeta() throws {
        let session = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: session) }
        let date = { (iso: String) in Self.date(iso) ?? .distantPast }

        SessionManager.setRecordingTimes(
            session,
            startedAt: date("2026-11-02T10:00:12.500Z"),
            endedAt: date("2026-11-02T10:28:41.250Z"),
        )
        SessionManager.setAutomaticName(session, "Budget review", source: .calendar)
        SessionManager.setNotes(session, "Bring the Q4 numbers.")
        SessionManager.appendParticipants(session, observed: [
            SessionParticipant(
                name: "Dana Levi",
                firstSeenAt: date("2026-11-02T10:01:05.000Z"),
                lastSeenAt: date("2026-11-02T10:28:00.000Z"),
                isMe: false,
                isHost: true,
                isCoHost: false,
                isGuest: false,
            ),
            SessionParticipant(
                name: "Alex Kim",
                firstSeenAt: date("2026-11-02T10:00:30.000Z"),
                lastSeenAt: date("2026-11-02T10:28:30.000Z"),
                isMe: true,
                isHost: false,
                isCoHost: false,
                isGuest: false,
            ),
        ])
        let transcription = PipelineUsage(
            backend: "whisperkit",
            model: "openai_whisper-large-v3_turbo",
            inputTokens: nil,
            outputTokens: nil,
            audioSeconds: 1_709.25,
            costUSD: nil,
            durationSeconds: 95.25,
            completedAt: date("2026-11-02T10:30:02.000Z"),
        )
        // Same call as `PipelineRunner.commitTranscript`.
        let transcriptMeta: [String: Any?] = ["language": "auto", "detected_language": "en"]
        try Self.commit(.transcription, in: session, usage: transcription, meta: transcriptMeta)
        let summarization = PipelineUsage(
            backend: "openai",
            model: "gpt-4o-mini",
            inputTokens: 5_200,
            outputTokens: 410,
            audioSeconds: nil,
            costUSD: 0.0625,
            durationSeconds: 8.5,
            completedAt: date("2026-11-02T10:31:10.000Z"),
        )
        // Same call as `PipelineRunner.commitSummary`.
        try Self.commit(.summarization, in: session, usage: summarization)
        let event = CalendarEvent(
            title: "Budget review",
            start: date("2026-11-02T10:00:00.000Z"),
            end: date("2026-11-02T10:30:00.000Z"),
            isAllDay: false,
            calendarTitle: "Work",
            externalID: "evt-123",
            organizerEmail: "dana@example.com",
            selfStatus: .accepted,
            attendees: [
                .init(name: "Dana Levi", email: "dana@example.com", status: .accepted),
                .init(name: nil, email: "sam@example.com", status: .tentative),
            ],
        )
        SessionManager.setCalendarEvent(session, event, stage: .start)

        let written = try Self.json(session.appendingPathComponent("meta.json"))
        let pinned = try Self.json(E2EPaths.sessions.appendingPathComponent("\(Self.current)/meta.json"))
        #expect(written == pinned)
    }

    /// Commit a stage result with its usage record, through the writer the pipeline uses.
    private static func commit(
        _ stage: PipelineStage,
        in session: URL,
        usage: PipelineUsage,
        meta: [String: Any?] = [:],
    ) throws {
        var meta = meta
        meta[stage == .transcription ? "transcription_meta" : "summarization_meta"] = usage.dict()
        try SessionManager.commitResult(stage, in: session, files: [stage.resultFile: "text"], meta: meta)
    }

    @Test("The current transcript and timing writers produce the pinned v0.3 files")
    func writersMatchPinnedTranscriptAndTiming() throws {
        let pinnedFolder = E2EPaths.sessions.appendingPathComponent(Self.current)
        let you = "You"
        let them = "Them"
        let transcript = TranscriptFormatter.formatDual([
            LabeledSegment(start: 0, end: 7.4, speaker: you, text: "Hi Dana, thanks for joining the call today."),
            LabeledSegment(start: 7.2, end: 14, speaker: them, text: "Happy to be here. Shall we start?"),
            LabeledSegment(start: 15, end: 72.8, speaker: you, text: "Yes, the budget for the next quarter is ready."),
            LabeledSegment(start: 6_005, end: 6_009, speaker: them, text: "Please send it to me before Friday."),
        ])
        let pinnedTranscript = try String(
            contentsOf: pinnedFolder.appendingPathComponent("transcript.txt"),
            encoding: .utf8,
        )
        #expect(transcript == pinnedTranscript)

        let timingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("timing-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: timingURL) }
        try TimingMetadata(
            micStartEpoch: 1_793_613_612.5,
            sysStartEpoch: 1_793_613_612.75,
            sysDeclaredSampleRate: 48_000,
            sysEffectiveSampleRate: 47_998.5,
        ).write(to: timingURL)
        #expect(try Self.json(timingURL) == Self.json(pinnedFolder.appendingPathComponent("timing.json")))
    }
}
