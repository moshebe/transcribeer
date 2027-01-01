import Foundation
import Testing
@testable import TranscribeerApp

struct UsageStoreTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let record = UsageRecord(
        month: UsageMonth(year: 2027, month: 1),
        stage: .transcription,
        backend: "openai",
        model: "whisper-1",
        audioSeconds: 60,
        costUSD: 0.006,
        isNewMeeting: true,
    )

    // MARK: - Running record

    @Test("Nothing is written before start")
    func noWriteBeforeStart() throws {
        let url = try tempDir().appendingPathComponent("usage.jsonl")
        let ledger = UsageLedger(url: url)
        ledger.append(Self.record)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(ledger.read() == .empty)
    }

    @Test("Start writes the start date once; lines add up after it")
    func startAndAppend() throws {
        let url = try tempDir().appendingPathComponent("sub/usage.jsonl")
        let ledger = UsageLedger(url: url)
        let first = UsageReportTests.date("2027-01-01T08:00:00Z")
        ledger.start(now: first)
        ledger.start(now: UsageReportTests.date("2027-02-01T08:00:00Z"))
        ledger.append(Self.record)
        ledger.append(Self.record)
        let contents = ledger.read()
        #expect(contents.startedAt == first)
        #expect(contents.records == [Self.record, Self.record])
    }

    @Test("A line cut short and a bad line are skipped; the next line stays whole")
    func damagedLines() throws {
        let url = try tempDir().appendingPathComponent("usage.jsonl")
        let ledger = UsageLedger(url: url)
        ledger.start()
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n{\"month\":\"2027-01\",\"sta".utf8))
        try handle.close()
        ledger.append(Self.record)
        #expect(ledger.read().records == [Self.record])
    }

    @Test("A deleted file starts again at the next line")
    func deletedFile() throws {
        let url = try tempDir().appendingPathComponent("usage.jsonl")
        let ledger = UsageLedger(url: url)
        ledger.start(now: UsageReportTests.date("2027-01-01T08:00:00Z"))
        try FileManager.default.removeItem(at: url)
        let later = UsageReportTests.date("2027-01-15T08:00:00Z")
        ledger.append(Self.record, now: later)
        #expect(ledger.read() == UsageLedger.Contents(startedAt: later, records: [Self.record]))
    }

    // MARK: - Session folders

    private func writeJSON(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private static func usage(_ backend: String, _ completed: String, seconds: Double? = nil, cost: Double? = nil)
        -> [String: Any] {
        var out: [String: Any] = ["backend": backend, "model": "m", "completed_at": completed, "duration_seconds": 1]
        if let seconds { out["audio_seconds"] = seconds }
        if let cost { out["cost_usd"] = cost }
        return out
    }

    @Test("A session gives its current and previous records; the earliest transcription is the meeting")
    func sessionRecords() throws {
        let dir = try tempDir()
        try writeJSON([
            "name": "Sample",
            "transcription_meta": Self.usage("openai", "2027-01-10T10:00:00.000Z", seconds: 600, cost: 0.06),
            "summarization_meta": Self.usage("ollama", "2027-01-10T10:05:00.000Z", cost: 0),
            "outline_meta": Self.usage("openai", "2027-01-10T10:06:00.000Z", cost: 0.02),
        ], to: dir.appendingPathComponent("meta.json"))
        try writeJSON(
            ["transcription_meta": Self.usage("whisperkit", "2026-12-30T10:00:00.000Z", seconds: 600, cost: 0)],
            to: dir.appendingPathComponent("previous/transcription.json"),
        )
        // A restore left the same summary record in both places: it counts once.
        try writeJSON(
            ["summarization_meta": Self.usage("ollama", "2027-01-10T10:05:00.000Z", cost: 0)],
            to: dir.appendingPathComponent("previous/summarization.json"),
        )
        let records = SessionUsageScanner.read(dir, calendar: UsageReportTests.utc)
        #expect(records.count == 4)
        let outline = try #require(records.first { $0.record.stage == .outline })
        #expect(outline.record.billing == .apiKey)
        #expect(outline.record.costUSD == 0.02)
        let meetings = records.filter(\.record.isNewMeeting)
        #expect(meetings.map(\.record.backend) == ["whisperkit"])
        #expect(meetings.first?.record.month == UsageMonth(year: 2026, month: 12))
    }

    @Test("The scanner reads a changed folder again and drops a deleted one")
    func scannerCache() throws {
        let root = try tempDir()
        let one = root.appendingPathComponent("one")
        let two = root.appendingPathComponent("two")
        try writeJSON(["transcription_meta": Self.usage("openai", "2027-01-10T10:00:00.000Z", cost: 0.1)],
                      to: one.appendingPathComponent("meta.json"))
        try writeJSON(["transcription_meta": Self.usage("openai", "2027-01-11T10:00:00.000Z", cost: 0.2)],
                      to: two.appendingPathComponent("meta.json"))
        let scanner = SessionUsageScanner()
        #expect(scanner.records(sessionsDir: root.path).count == 2)

        try writeJSON(["transcription_meta": Self.usage("gemini", "2027-01-12T10:00:00.000Z", cost: 0.3)],
                      to: one.appendingPathComponent("meta.json"))
        try FileManager.default.removeItem(at: two)
        let records = scanner.records(sessionsDir: root.path)
        #expect(records.map(\.record.backend) == ["gemini"])
    }

    @Test("The pinned sessions read: old ones without usage give nothing")
    func pinnedSessions() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("tests/e2e/sessions")
        let records = SessionUsageScanner().records(sessionsDir: root.path)
        let summary = try #require(records.first { $0.record.stage == .summary })
        #expect(summary.record.backend == "openai")
        #expect(summary.record.inputTokens == 5200)
        #expect(summary.record.billing == .apiKey)
        #expect(records.contains { $0.record.backend == "whisperkit" && $0.record.isNewMeeting })
    }

    @Test("A report of 1,000 meetings reads no file the second time")
    func thousandMeetings() throws {
        let root = try tempDir()
        let metas = (0..<1000).map { root.appendingPathComponent(String(format: "s%04d/meta.json", $0)) }
        for meta in metas {
            try writeJSON(
                ["transcription_meta": Self.usage("openai", "2027-01-10T10:00:00.000Z", seconds: 60, cost: 0.006)],
                to: meta,
            )
        }
        let scanner = SessionUsageScanner()
        let first = scanner.records(sessionsDir: root.path)
        #expect(first.count == 1000)

        // No file can be read now; its stamp (inode, size, time) is the same.
        // So the second report can only come from the cache. No clock: a time
        // limit fails on a busy machine.
        let fileManager = FileManager.default
        for meta in metas { try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: meta.path) }
        defer {
            for meta in metas { try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta.path) }
        }
        #expect(SessionManager.readMeta(metas[0].deletingLastPathComponent()).isEmpty, "the file is still readable")
        #expect(scanner.records(sessionsDir: root.path) == first)
    }

    // MARK: - Config

    @Test("The monthly limit is saved and read; a whole number reads too")
    func configRoundTrip() throws {
        let path = try tempDir().appendingPathComponent("config.toml")
        var config = AppConfig()
        #expect(!config.usage.monthlyLimitEnabled)
        config.usage = .init(monthlyLimitEnabled: true, monthlyLimitUSD: 12.5)
        ConfigManager.save(config, to: path)
        #expect(ConfigManager.load(from: path).usage == config.usage)

        let handWritten = "[usage]\nmonthly_limit_enabled = true\nmonthly_limit_usd = 30\n"
        try handWritten.write(to: path, atomically: true, encoding: .utf8)
        #expect(ConfigManager.load(from: path).usage == .init(monthlyLimitEnabled: true, monthlyLimitUSD: 30))
    }
}
