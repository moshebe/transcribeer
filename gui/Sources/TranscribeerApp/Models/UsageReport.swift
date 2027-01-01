import Foundation

/// The runs of one service (or one model of it) in one month, added up.
struct UsageTotal: Identifiable, Equatable, Sendable {
    let stage: UsageRecord.Stage
    let backend: String
    /// Set for the CSV rows, `nil` for a service row on the page.
    let model: String?
    var runs = 0
    /// Exact: measured audio length.
    var audioSeconds: Double = 0
    /// Exact: token counts the service reported.
    var inputTokens = 0
    var outputTokens = 0
    /// Sum of the estimated costs that have a price.
    var estimatedCost: Double = 0
    /// Paid runs whose model had no price: their cost is not in `estimatedCost`.
    var unpricedRuns = 0

    var billing: UsageBilling { .of(stage: stage, backend: backend) }
    var id: String { [stage.rawValue, backend, model ?? ""].joined(separator: "|") }
    var serviceName: String { UsageReport.serviceName(stage: stage, backend: backend) }

    mutating func add(_ record: UsageRecord) {
        runs += 1
        audioSeconds += record.audioSeconds ?? 0
        inputTokens += record.inputTokens ?? 0
        outputTokens += record.outputTokens ?? 0
        guard record.billing == .apiKey else { return }
        if let cost = record.costUSD {
            estimatedCost += cost
        } else {
            unpricedRuns += 1
        }
    }
}

/// One month on the Usage page.
struct UsageMonthTotal: Identifiable, Equatable, Sendable {
    let month: UsageMonth
    /// Meetings transcribed for the first time in the month.
    var meetings = 0
    /// One total for each service, paid first, then by name.
    var services: [UsageTotal] = []

    var id: UsageMonth { month }
    var isEmpty: Bool { services.isEmpty && meetings == 0 }

    /// Audio transcribed, re-runs included: each run is work done.
    var transcribedSeconds: Double { seconds { $0.stage == .transcription } }
    var estimatedCost: Double { services.reduce(0) { $0 + $1.estimatedCost } }
    var unpricedRuns: Int { services.reduce(0) { $0 + $1.unpricedRuns } }
    var hasPaidRuns: Bool { services.contains { $0.billing == .apiKey } }

    /// Transcription hours of one billing kind.
    func transcribedSeconds(_ billing: UsageBilling) -> Double {
        seconds { $0.stage == .transcription && $0.billing == billing }
    }

    func runs(_ billing: UsageBilling) -> Int {
        services.filter { $0.billing == billing }.reduce(0) { $0 + $1.runs }
    }

    private func seconds(where include: (UsageTotal) -> Bool) -> Double {
        services.filter(include).reduce(0) { $0 + $1.audioSeconds }
    }
}

/// What the runs add up to: the current month and the 11 before it.
///
/// Sources: the running record (`UsageLedger`) from the day it started, and
/// the records in the session folders before that day. A session record has
/// the time its run finished, so the two never count the same run twice.
struct UsageReport: Equatable, Sendable {
    static let monthCount = 12

    /// Oldest first; the last one is the current month.
    let months: [UsageMonthTotal]
    /// Rows of the CSV: one for each month, service and model.
    let modelRows: [(month: UsageMonth, total: UsageTotal)]
    /// When the running record started. Before it, a re-run or a deleted
    /// meeting may be missing. `nil` when it has not started.
    let completeFrom: Date?

    var current: UsageMonthTotal { months.last ?? UsageMonthTotal(month: UsageMonth(Date())) }
    var isEmpty: Bool { months.allSatisfy(\.isEmpty) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.months == rhs.months && lhs.completeFrom == rhs.completeFrom
    }

    static func build(
        ledger: UsageLedger.Contents,
        sessions: [DatedUsageRecord],
        now: Date = Date(),
        calendar: Calendar = UsageMonth.calendar,
    ) -> Self {
        let start = ledger.startedAt
        let older = sessions.filter { start == nil || $0.completedAt < (start ?? .distantFuture) }.map(\.record)
        let records = older + ledger.records

        let last = UsageMonth(now, calendar: calendar)
        let range = (0..<monthCount).reversed().map { last.minus($0) }
        let inRange = Set(range)
        var byService: [UsageMonth: [String: UsageTotal]] = [:]
        var byModel: [UsageMonth: [String: UsageTotal]] = [:]
        var meetings: [UsageMonth: Int] = [:]
        for record in records where inRange.contains(record.month) {
            if record.isNewMeeting { meetings[record.month, default: 0] += 1 }
            let service = UsageTotal(stage: record.stage, backend: record.backend, model: nil)
            byService[record.month, default: [:]][service.id, default: service].add(record)
            let model = UsageTotal(stage: record.stage, backend: record.backend, model: record.model)
            byModel[record.month, default: [:]][model.id, default: model].add(record)
        }

        let months = range.map { month in
            UsageMonthTotal(
                month: month,
                meetings: meetings[month] ?? 0,
                services: sorted(Array((byService[month] ?? [:]).values)),
            )
        }
        let rows = range.flatMap { month in
            sorted(Array((byModel[month] ?? [:]).values)).map { (month: month, total: $0) }
        }
        return Self(months: months, modelRows: rows, completeFrom: start)
    }

    /// Paid first, then subscriptions, then this Mac; transcription before
    /// summary, then outline, then profile; then by name.
    private static func sorted(_ totals: [UsageTotal]) -> [UsageTotal] {
        let order = UsageBilling.allCases
        func rank(_ total: UsageTotal) -> Int {
            let stage = switch total.stage {
            case .transcription: 0
            case .summary: 1
            case .outline: 2
            case .profile: 3
            }
            return (order.firstIndex(of: total.billing) ?? 0) * 4 + stage
        }
        return totals.sorted { lhs, rhs in
            (rank(lhs), lhs.serviceName, lhs.model ?? "") < (rank(rhs), rhs.serviceName, rhs.model ?? "")
        }
    }

    /// Product name of a stored backend tag.
    static func serviceName(stage: UsageRecord.Stage, backend: String) -> String {
        switch (stage, backend) {
        case (_, "openai"): "OpenAI"
        case (_, "gemini"): "Gemini"
        case (_, "anthropic"): "Anthropic"
        case (_, "ollama"): "Ollama"
        case (_, "whisperkit"): "WhisperKit"
        case (_, "tinyasr"): "TinyASR"
        case (_, "speech_analyzer"): "Apple SpeechAnalyzer"
        case (_, "gemini_subscription"): "Gemini (Google subscription)"
        case (_, "claude_subscription"): "Claude Code (subscription)"
        case (_, "codex_subscription"): "Codex (ChatGPT subscription)"
        case (_, "cursor_subscription"): "Cursor (subscription)"
        default: backend
        }
    }
}

// MARK: - CSV

extension UsageReport {
    static let csvHeader = [
        "month", "stage", "service", "model", "billing", "runs", "audio_hours",
        "input_tokens", "output_tokens", "estimated_cost_usd", "runs_without_price",
    ]

    /// One row for each month, service and model. Numbers use a dot and no
    /// grouping, so any spreadsheet reads them. A subscription or a run on
    /// this Mac has an empty cost: it has no price.
    func csv() -> String {
        var lines = [Self.csvHeader.joined(separator: ",")]
        for (month, total) in modelRows {
            let paid = total.billing == .apiKey
            let fields = [
                month.description,
                total.stage.rawValue,
                total.serviceName,
                total.model ?? "",
                total.billing.rawValue,
                String(total.runs),
                Self.number(total.audioSeconds / 3600, digits: 3),
                String(total.inputTokens),
                String(total.outputTokens),
                paid ? Self.number(total.estimatedCost, digits: 4) : "",
                paid ? String(total.unpricedRuns) : "",
            ]
            lines.append(fields.map(Self.csvField).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func number(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
