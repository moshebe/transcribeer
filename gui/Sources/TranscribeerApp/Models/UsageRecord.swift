import Foundation

/// How a run is paid for. Decides what the Usage page shows for it.
enum UsageBilling: String, CaseIterable, Sendable {
    /// An API key: each request costs money. The cost is an estimate.
    case apiKey = "api_key"
    /// A subscription the user already pays for: runs and hours, no price.
    case subscription
    /// This Mac: free.
    case local

    /// The billing of a stored backend tag. An unknown tag counts as paid, so
    /// a cost is never hidden.
    static func of(stage: UsageRecord.Stage, backend: String) -> Self {
        switch stage {
        case .transcription:
            guard let known = TranscriptionBackend(rawValue: backend) else { return .apiKey }
            if known.isLocal { return .local }
            return known == .geminiSubscription ? .subscription : .apiKey
        case .summary, .outline, .profile:
            guard let known = LLMBackend(rawValue: backend) else { return .apiKey }
            if known == .ollama { return .local }
            return known.subscriptionCLI != nil ? .subscription : .apiKey
        }
    }
}

/// A month in the Gregorian calendar, as `yyyy-MM`. The key of the running
/// record and the CSV; the page formats it with the system calendar.
struct UsageMonth: Hashable, Comparable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(_ date: Date, calendar: Calendar = Self.calendar) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1)
    }

    /// Parse `yyyy-MM`. `nil` for anything else.
    init?(key: String) {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month)
        else { return nil }
        self.init(year: year, month: month)
    }

    var description: String { String(format: "%04d-%02d", year, month) }

    /// First moment of the month, for display.
    func firstDay(calendar: Calendar = Self.calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
    }

    /// The month `count` months before this one.
    func minus(_ count: Int) -> Self {
        let index = year * 12 + (month - 1) - count
        return Self(year: index / 12, month: index % 12 + 1)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }
}

/// One finished transcription or summary: what the Usage page adds up. No
/// title, no session id: the running record holds nothing about a meeting
/// but its counts.
struct UsageRecord: Equatable, Sendable {
    enum Stage: String, Sendable {
        case transcription
        case summary
        /// The extra AI read of the transcript for `outline.json`.
        case outline
        /// A prompt profile written by the AI from the user's description.
        /// No meeting: it counts as a run of the summary's service.
        case profile
    }

    let month: UsageMonth
    let stage: Stage
    let backend: String
    let model: String
    /// Measured length of the audio file. Exact.
    let audioSeconds: Double?
    /// Token counts the service reported. Exact when present.
    let inputTokens: Int?
    let outputTokens: Int?
    /// Estimated cost in USD from the price list at run time. `nil` when the
    /// model had no price.
    let costUSD: Double?
    /// The first transcription of a meeting: counts one meeting.
    let isNewMeeting: Bool

    var billing: UsageBilling { .of(stage: stage, backend: backend) }

    init(
        month: UsageMonth,
        stage: Stage,
        backend: String,
        model: String,
        audioSeconds: Double? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        costUSD: Double? = nil,
        isNewMeeting: Bool = false,
    ) {
        self.month = month
        self.stage = stage
        self.backend = backend
        self.model = model
        self.audioSeconds = audioSeconds
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
        self.isNewMeeting = isNewMeeting
    }

    /// The record of a `PipelineUsage` saved in `meta.json`.
    init(_ usage: PipelineUsage, stage: Stage, isNewMeeting: Bool, calendar: Calendar = UsageMonth.calendar) {
        self.init(
            month: UsageMonth(usage.completedAt, calendar: calendar),
            stage: stage,
            backend: usage.backend,
            model: usage.model,
            audioSeconds: usage.audioSeconds,
            inputTokens: usage.inputTokens,
            outputTokens: usage.outputTokens,
            costUSD: usage.costUSD,
            isNewMeeting: isNewMeeting,
        )
    }
}

// MARK: - JSON line

extension UsageRecord {
    /// One line of `usage.jsonl`. Optional values are left out.
    func jsonObject() -> [String: Any] {
        var out: [String: Any] = [
            "month": month.description,
            "stage": stage.rawValue,
            "backend": backend,
            "model": model,
        ]
        if let audioSeconds { out["audio_seconds"] = audioSeconds }
        if let inputTokens { out["input_tokens"] = inputTokens }
        if let outputTokens { out["output_tokens"] = outputTokens }
        if let costUSD { out["cost_usd"] = costUSD }
        if isNewMeeting { out["new_meeting"] = true }
        return out
    }

    init?(jsonObject dict: [String: Any]) {
        guard let monthKey = dict["month"] as? String,
              let month = UsageMonth(key: monthKey),
              let stageName = dict["stage"] as? String,
              let stage = Stage(rawValue: stageName),
              let backend = dict["backend"] as? String,
              let model = dict["model"] as? String
        else { return nil }
        self.init(
            month: month,
            stage: stage,
            backend: backend,
            model: model,
            audioSeconds: (dict["audio_seconds"] as? NSNumber)?.doubleValue,
            inputTokens: (dict["input_tokens"] as? NSNumber)?.intValue,
            outputTokens: (dict["output_tokens"] as? NSNumber)?.intValue,
            costUSD: (dict["cost_usd"] as? NSNumber)?.doubleValue,
            isNewMeeting: dict["new_meeting"] as? Bool ?? false,
        )
    }
}
