import AppKit
import Foundation
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "usage-limit")

/// A paid run skipped because the month is over the user's limit.
enum UsageLimitError: LocalizedError, Equatable {
    case skipped

    var errorDescription: String? {
        switch self {
        case .skipped:
            "Skipped, because this month's estimated cost is over your limit. "
                + "To run it, open the meeting and start it again."
        }
    }
}

/// What to do before a run, from the limit settings alone.
enum UsageLimitPolicy {
    enum Decision: Equatable {
        case run
        case ask
    }

    /// Ask only before a paid run, when the limit is on, the month is at or
    /// over it, and the user did not say "Continue" for this month and limit.
    static func decide(
        billing: UsageBilling,
        settings: AppConfig.UsageSettings,
        spent: Double,
        approval: String?,
        month: UsageMonth,
    ) -> Decision {
        guard billing == .apiKey, settings.monthlyLimitEnabled, spent >= settings.monthlyLimitUSD else { return .run }
        return approval == approvalKey(month: month, limit: settings.monthlyLimitUSD) ? .run : .ask
    }

    /// A "Continue" holds for one month and one limit: a new month or a
    /// changed limit asks again.
    static func approvalKey(month: UsageMonth, limit: Double) -> String {
        "\(month)|\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), limit))"
    }

    /// `true` when this run moved the month to or over the limit: tell the
    /// user once.
    static func shouldNotify(
        settings: AppConfig.UsageSettings,
        spent: Double,
        notified: String?,
        month: UsageMonth,
    ) -> Bool {
        settings.monthlyLimitEnabled && spent >= settings.monthlyLimitUSD
            && notified != approvalKey(month: month, limit: settings.monthlyLimitUSD)
    }
}

/// The question before a paid run when the month is over the limit.
struct UsageLimitQuestion: Equatable {
    let spent: Double
    let limit: Double
    let service: String
    let sessionName: String
}

/// Asks before a paid run when the month's estimated cost is over the limit,
/// and tells the user once when a run passes it. Local and subscription runs
/// never wait, and a recording never stops: while one records, the question
/// waits until it ends.
@MainActor
final class UsageLimitGate {
    static let shared = UsageLimitGate()

    /// Shows the question. Tests replace it.
    var ask: (UsageLimitQuestion) async -> Bool = { UsageLimitGate.askWithAlert($0) }
    /// This month's estimated cost. Tests replace it.
    var spentThisMonth: (String) async -> Double = { await UsageStore.report(sessionsDir: $0).current.estimatedCost }
    var now: () -> Date = Date.init

    private let defaults: UserDefaults
    private var isBusy = false
    static let approvalDefaultsKey = "usageLimitApproval"
    static let noticeDefaultsKey = "usageLimitNotice"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Throws `UsageLimitError.skipped` when the user skips the run, and
    /// `CancellationError` when the job is cancelled while it waits.
    func check(
        stage: UsageRecord.Stage,
        backend: String,
        config: AppConfig,
        sessionName: String,
        isRecording: @escaping () -> Bool,
    ) async throws {
        let billing = UsageBilling.of(stage: stage, backend: backend)
        guard billing == .apiKey, config.usage.monthlyLimitEnabled else { return }
        let approved = try await allowed(
            stage: stage,
            backend: backend,
            config: config,
            sessionName: sessionName,
            isRecording: isRecording,
        )
        guard approved else { throw UsageLimitError.skipped }
    }

    /// After a paid run is saved: tell the user once when the month is at or
    /// over the limit.
    func runFinished(stage: UsageRecord.Stage, backend: String, config: AppConfig) async {
        guard UsageBilling.of(stage: stage, backend: backend) == .apiKey, config.usage.monthlyLimitEnabled
        else { return }
        let spent = await spentThisMonth(config.sessionsDir)
        let month = UsageMonth(now())
        let settings = config.usage
        guard UsageLimitPolicy.shouldNotify(
            settings: settings,
            spent: spent,
            notified: defaults.string(forKey: Self.noticeDefaultsKey),
            month: month,
        ) else { return }
        defaults.set(UsageLimitPolicy.approvalKey(month: month, limit: settings.monthlyLimitUSD),
                     forKey: Self.noticeDefaultsKey)
        logger.info("usage: monthly limit reached")
        NotificationManager.notifyUsageLimit(
            spent: UsageFormat.cost(spent),
            limit: UsageFormat.cost(settings.monthlyLimitUSD),
        )
    }

    // MARK: - Private

    private func allowed(
        stage: UsageRecord.Stage,
        backend: String,
        config: AppConfig,
        sessionName: String,
        isRecording: @escaping () -> Bool,
    ) async throws -> Bool {
        // One check at a time: a second paid run waits for the first answer.
        while isBusy {
            try await Task.sleep(for: .milliseconds(200))
        }
        isBusy = true
        defer { isBusy = false }
        let month = UsageMonth(now())
        let spent = await spentThisMonth(config.sessionsDir)
        let decision = UsageLimitPolicy.decide(
            billing: .apiKey,
            settings: config.usage,
            spent: spent,
            approval: defaults.string(forKey: Self.approvalDefaultsKey),
            month: month,
        )
        guard decision == .ask else { return true }

        // The question never covers a meeting that is being recorded.
        while isRecording() {
            try await Task.sleep(for: .seconds(2))
        }
        let question = UsageLimitQuestion(
            spent: spent,
            limit: config.usage.monthlyLimitUSD,
            service: UsageReport.serviceName(stage: stage, backend: backend),
            sessionName: sessionName,
        )
        let approved = await ask(question)
        logger.info("usage: limit question answered approved=\(approved, privacy: .public)")
        if approved {
            defaults.set(UsageLimitPolicy.approvalKey(month: month, limit: config.usage.monthlyLimitUSD),
                         forKey: Self.approvalDefaultsKey)
        }
        try Task.checkCancellation()
        return approved
    }

    private static func askWithAlert(_ question: UsageLimitQuestion) -> Bool {
        let alert = NSAlert()
        alert.messageText = "This month's estimated cost is over your limit"
        alert.informativeText = """
        Estimated cost this month: \(UsageFormat.cost(question.spent)). \
        Your limit: \(UsageFormat.cost(question.limit)).
        The next step sends “\(question.sessionName)” to \(question.service), which costs money. \
        Recording and work on this Mac continue as usual.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue This Month")
        alert.addButton(withTitle: "Skip This Step")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
