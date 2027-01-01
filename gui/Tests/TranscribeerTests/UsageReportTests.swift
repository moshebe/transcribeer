import Foundation
import Testing
@testable import TranscribeerApp

struct UsageReportTests {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    static func date(_ text: String) -> Date {
        SessionManager.isoFormatter.date(from: text) ?? ISO8601DateFormatter().date(from: text) ?? .distantPast
    }

    static let jan = UsageMonth(year: 2027, month: 1)
    static let dec = UsageMonth(year: 2026, month: 12)

    // MARK: - Month

    @Test("A month key parses and prints as yyyy-MM")
    func monthKey() {
        #expect(UsageMonth(key: "2027-01") == Self.jan)
        #expect(Self.jan.description == "2027-01")
        #expect(UsageMonth(key: "2027-13") == nil)
        #expect(UsageMonth(key: "January") == nil)
    }

    @Test("Going back crosses the year")
    func monthMinus() {
        #expect(Self.jan.minus(1) == Self.dec)
        #expect(Self.jan.minus(12) == UsageMonth(year: 2026, month: 1))
        #expect(Self.jan.minus(13) == UsageMonth(year: 2025, month: 12))
    }

    // MARK: - Billing

    @Test("Each backend has its billing", arguments: [
        (UsageRecord.Stage.transcription, "whisperkit", UsageBilling.local),
        (.transcription, "tinyasr", .local),
        (.transcription, "speech_analyzer", .local),
        (.transcription, "openai", .apiKey),
        (.transcription, "gemini", .apiKey),
        (.transcription, "gemini_subscription", .subscription),
        (.summary, "ollama", .local),
        (.summary, "openai", .apiKey),
        (.summary, "anthropic", .apiKey),
        (.summary, "gemini", .apiKey),
        (.summary, "claude_subscription", .subscription),
        (.summary, "codex_subscription", .subscription),
        (.summary, "cursor_subscription", .subscription),
        (.summary, "some-new-service", .apiKey),
    ])
    func billing(stage: UsageRecord.Stage, backend: String, expected: UsageBilling) {
        #expect(UsageBilling.of(stage: stage, backend: backend) == expected)
    }

    // MARK: - JSON line

    @Test("A record keeps every value through a JSON line")
    func recordRoundTrip() throws {
        let record = UsageRecord(
            month: Self.jan,
            stage: .summary,
            backend: "openai",
            model: "gpt-4o-mini",
            inputTokens: 5200,
            outputTokens: 410,
            costUSD: 0.25,
        )
        let data = try JSONSerialization.data(withJSONObject: record.jsonObject())
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(UsageRecord(jsonObject: object) == record)
        // Nothing about the meeting is in the line.
        #expect(Set(object.keys) == ["month", "stage", "backend", "model", "input_tokens", "output_tokens", "cost_usd"])
    }

    // MARK: - Report

    private func record(
        _ month: UsageMonth,
        _ stage: UsageRecord.Stage,
        _ backend: String,
        model: String = "m",
        seconds: Double? = nil,
        cost: Double? = nil,
        new: Bool = false,
    ) -> UsageRecord {
        UsageRecord(
            month: month,
            stage: stage,
            backend: backend,
            model: model,
            audioSeconds: seconds,
            costUSD: cost,
            isNewMeeting: new,
        )
    }

    @Test("Session records before the start of the running record count, later ones come from it")
    func splitAtLedgerStart() {
        let start = Self.date("2027-01-10T00:00:00Z")
        let before = DatedUsageRecord(
            completedAt: Self.date("2027-01-05T09:00:00Z"),
            record: record(Self.jan, .transcription, "openai", seconds: 3600, cost: 0.36, new: true),
        )
        let after = DatedUsageRecord(
            completedAt: Self.date("2027-01-12T09:00:00Z"),
            record: record(Self.jan, .transcription, "openai", seconds: 1800, cost: 0.18, new: true),
        )
        // The run after the start is in the file too, and a re-run that
        // replaced an older record is only there.
        let ledger = UsageLedger.Contents(startedAt: start, records: [
            after.record,
            record(Self.jan, .transcription, "openai", seconds: 1800, cost: 0.18),
        ])
        let report = UsageReport.build(
            ledger: ledger, sessions: [before, after], now: Self.date("2027-01-20T00:00:00Z"), calendar: Self.utc,
        )
        let month = report.current
        #expect(month.month == Self.jan)
        #expect(month.meetings == 2)
        #expect(month.transcribedSeconds == 7200)
        #expect(abs(month.estimatedCost - 0.72) < 0.000_1)
        #expect(report.completeFrom == start)
    }

    @Test("Without a running record every session record counts")
    func noLedger() {
        let dated = DatedUsageRecord(
            completedAt: Self.date("2026-12-05T09:00:00Z"),
            record: record(Self.dec, .summary, "anthropic", cost: 0.05),
        )
        let report = UsageReport.build(ledger: .empty, sessions: [dated], now: Self.date("2027-01-20T00:00:00Z"))
        #expect(report.months.count == 12)
        #expect(report.months.first?.month == UsageMonth(year: 2026, month: 2))
        #expect(report.months.last?.month == Self.jan)
        #expect(report.months[10].estimatedCost == 0.05)
        #expect(report.completeFrom == nil)
        #expect(!report.isEmpty)
    }

    @Test("Subscriptions and this Mac have no cost; a paid run without a price is counted apart")
    func billingTotals() throws {
        let ledger = UsageLedger.Contents(startedAt: Self.date("2026-01-01T00:00:00Z"), records: [
            record(Self.jan, .transcription, "gemini_subscription", seconds: 600, cost: 0),
            record(Self.jan, .transcription, "whisperkit", seconds: 1200, cost: 0, new: true),
            record(Self.jan, .summary, "claude_subscription", cost: 0),
            record(Self.jan, .summary, "ollama", cost: 0),
            record(Self.jan, .summary, "openai", model: "new-model", cost: nil),
            record(Self.jan, .summary, "openai", model: "gpt-4o", cost: 0.02),
        ])
        let report = UsageReport.build(ledger: ledger, sessions: [], now: Self.date("2027-01-20T00:00:00Z"))
        let month = report.current
        #expect(month.estimatedCost == 0.02)
        #expect(month.unpricedRuns == 1)
        #expect(month.transcribedSeconds(.local) == 1200)
        #expect(month.transcribedSeconds(.subscription) == 600)
        #expect(month.runs(.subscription) == 2)
        // Paid first, then subscriptions, then this Mac.
        #expect(month.services.map(\.billing) == [.apiKey, .subscription, .subscription, .local, .local])
        let openai = try #require(month.services.first)
        #expect(openai.runs == 2)
        #expect(openai.unpricedRuns == 1)
    }

    @Test("Months outside the last 12 are left out")
    func oldMonthsLeftOut() {
        let ledger = UsageLedger.Contents(startedAt: nil, records: [
            record(UsageMonth(year: 2025, month: 12), .summary, "openai", cost: 9),
        ])
        let report = UsageReport.build(ledger: ledger, sessions: [], now: Self.date("2027-01-20T00:00:00Z"))
        #expect(report.isEmpty)
    }

    // MARK: - CSV

    @Test("The CSV has one row for each month, service and model, with plain numbers")
    func csv() {
        let ledger = UsageLedger.Contents(startedAt: nil, records: [
            record(Self.jan, .transcription, "openai", model: "gpt-4o-transcribe", seconds: 5400, cost: 0.54),
            record(Self.jan, .summary, "openai", model: "a,\"b\"", cost: 0.01),
            record(Self.jan, .summary, "claude_subscription", model: "sonnet", cost: 0),
        ])
        let report = UsageReport.build(ledger: ledger, sessions: [], now: Self.date("2027-01-20T00:00:00Z"))
        let lines = report.csv().split(separator: "\n").map(String.init)
        #expect(lines.first == UsageReport.csvHeader.joined(separator: ","))
        #expect(lines.contains("2027-01,transcription,OpenAI,gpt-4o-transcribe,api_key,1,1.500,0,0,0.5400,0"))
        #expect(lines.contains("2027-01,summary,OpenAI,\"a,\"\"b\"\"\",api_key,1,0.000,0,0,0.0100,0"))
        // A subscription has no price in the file either.
        #expect(lines.contains("2027-01,summary,Claude Code (subscription),sonnet,subscription,1,0.000,0,0,,"))
        #expect(lines.count == 4)
    }

    // MARK: - Formats

    @Test("Costs and hours follow the locale")
    func formats() {
        let english = Locale(identifier: "en_US")
        #expect(UsageFormat.cost(1234.5, locale: english) == "$1,234.50")
        #expect(UsageFormat.cost(0.004, locale: english) == "< $0.01")
        #expect(UsageFormat.cost(0, locale: english) == "$0.00")
        let hebrew = Locale(identifier: "he_IL")
        #expect(UsageFormat.cost(1234.5, locale: hebrew).contains("1,234.50"))
        #expect(!UsageFormat.hours(5400, locale: english).isEmpty)
        #expect(UsageFormat.hours(5400, locale: english).contains("1.5"))
    }
}
