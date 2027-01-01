import Foundation
import Testing
@testable import TranscribeerApp

@MainActor
struct UsageLimitTests {
    static let jan = UsageMonth(year: 2027, month: 1)
    static let on = AppConfig.UsageSettings(monthlyLimitEnabled: true, monthlyLimitUSD: 20)

    // MARK: - Policy

    @Test("Ask only before a paid run over an unapproved limit", arguments: [
        (UsageBilling.apiKey, on, 25.0, nil as String?, UsageLimitPolicy.Decision.ask),
        (.apiKey, on, 20.0, nil, .ask),
        (.apiKey, on, 19.99, nil, .run),
        (.apiKey, AppConfig.UsageSettings(), 500.0, nil, .run),
        (.subscription, on, 500.0, nil, .run),
        (.local, on, 500.0, nil, .run),
        (.apiKey, on, 25.0, "2027-01|20.00", .run),
        // A new month or a new limit asks again.
        (.apiKey, on, 25.0, "2026-12|20.00", .ask),
        (.apiKey, on, 25.0, "2027-01|10.00", .ask),
    ])
    func decide(
        billing: UsageBilling,
        settings: AppConfig.UsageSettings,
        spent: Double,
        approval: String?,
        expected: UsageLimitPolicy.Decision,
    ) {
        let decision = UsageLimitPolicy.decide(
            billing: billing,
            settings: settings,
            spent: spent,
            approval: approval,
            month: Self.jan,
        )
        #expect(decision == expected)
    }

    @Test("Tell the user once a month when the limit is passed")
    func notifyOnce() {
        #expect(UsageLimitPolicy.shouldNotify(settings: Self.on, spent: 21, notified: nil, month: Self.jan))
        let notified = "2027-01|20.00"
        #expect(!UsageLimitPolicy.shouldNotify(settings: Self.on, spent: 21, notified: notified, month: Self.jan))
        #expect(!UsageLimitPolicy.shouldNotify(settings: Self.on, spent: 5, notified: nil, month: Self.jan))
        #expect(!UsageLimitPolicy.shouldNotify(settings: .init(), spent: 50, notified: nil, month: Self.jan))
    }

    // MARK: - Gate

    private func gate(spent: Double, answer: Bool, asked: @escaping () -> Void) throws -> UsageLimitGate {
        let defaults = try #require(UserDefaults(suiteName: "usage-limit-\(UUID().uuidString)"))
        let gate = UsageLimitGate(defaults: defaults)
        gate.spentThisMonth = { _ in spent }
        gate.now = { UsageReportTests.date("2027-01-15T12:00:00Z") }
        gate.ask = { _ in
            asked()
            return answer
        }
        return gate
    }

    private func config(enabled: Bool = true) -> AppConfig {
        var config = AppConfig()
        config.usage = .init(monthlyLimitEnabled: enabled, monthlyLimitUSD: 20)
        return config
    }

    private func check(
        _ gate: UsageLimitGate,
        _ stage: UsageRecord.Stage,
        _ backend: String,
        config: AppConfig? = nil,
        isRecording: @escaping () -> Bool = { false },
    ) async throws {
        try await gate.check(
            stage: stage,
            backend: backend,
            config: config ?? self.config(),
            sessionName: "Sample",
            isRecording: isRecording,
        )
    }

    @Test("Work on this Mac and subscriptions never ask")
    func localNeverAsks() async throws {
        var asks = 0
        let gate = try gate(spent: 100, answer: false) { asks += 1 }
        for (stage, backend) in [
            (UsageRecord.Stage.transcription, "whisperkit"), (.transcription, "tinyasr"),
            (.transcription, "gemini_subscription"), (.summary, "ollama"), (.summary, "claude_subscription"),
        ] {
            try await check(gate, stage, backend)
        }
        #expect(asks == 0)
    }

    @Test("Continue holds for the rest of the month")
    func continueHolds() async throws {
        var asks = 0
        let gate = try gate(spent: 25, answer: true) { asks += 1 }
        try await check(gate, .summary, "openai")
        try await check(gate, .transcription, "openai")
        #expect(asks == 1)
    }

    @Test("Skip throws, and the next paid run asks again")
    func skipThrows() async throws {
        var asks = 0
        let gate = try gate(spent: 25, answer: false) { asks += 1 }
        await #expect(throws: UsageLimitError.skipped) {
            try await check(gate, .summary, "anthropic")
        }
        await #expect(throws: UsageLimitError.skipped) {
            try await check(gate, .summary, "anthropic")
        }
        #expect(asks == 2)
    }

    @Test("With the limit off, a paid run never asks")
    func offNeverAsks() async throws {
        var asks = 0
        let gate = try gate(spent: 1000, answer: false) { asks += 1 }
        try await check(gate, .summary, "openai", config: config(enabled: false))
        #expect(asks == 0)
    }

    @Test("The question waits while a recording is in progress")
    func waitsForRecording() async throws {
        var asks = 0
        var recording = true
        let gate = try gate(spent: 25, answer: true) { asks += 1 }
        let waiting = Task {
            try await check(gate, .summary, "openai", isRecording: { recording })
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(asks == 0)
        recording = false
        try await waiting.value
        #expect(asks == 1)
    }
}
