import Foundation
import Testing
@testable import TranscribeerApp

/// The `[pipeline]` keys for how many jobs run at once.
struct ConcurrencyConfigTests {
    private func withConfigFile<T>(_ body: (URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try body(dir.appendingPathComponent("config.toml"))
    }

    private func load(_ toml: String) throws -> AppConfig {
        try withConfigFile { path in
            try Data(toml.utf8).write(to: path)
            return ConfigManager.load(from: path)
        }
    }

    @Test("The limits survive a save and a load")
    func roundTrip() throws {
        var cfg = AppConfig()
        cfg.concurrency = ConcurrencyLimits(
            apiTranscriptions: 5,
            apiSummaries: 1,
            subscriptionTranscriptions: 2,
            subscriptionSummaries: 3,
        )
        let decoded = try withConfigFile { path in
            ConfigManager.save(cfg, to: path)
            return ConfigManager.load(from: path)
        }
        #expect(decoded.concurrency == cfg.concurrency)
    }

    @Test("An old file without the keys loads with the defaults")
    func oldFileUsesDefaults() throws {
        let cfg = try load("""
        [pipeline]
        mode = "record+transcribe"
        """)
        #expect(cfg.pipelineMode == "record+transcribe")
        #expect(cfg.concurrency == ConcurrencyLimits())
    }

    @Test("Values out of range are clamped on load")
    func clampedOnLoad() throws {
        let cfg = try load("""
        [pipeline]
        api_transcriptions_at_once = 40
        api_summaries_at_once = 0
        subscription_transcriptions_at_once = 3
        subscription_summaries_at_once = -1
        """)
        #expect(cfg.concurrency == ConcurrencyLimits(
            apiTranscriptions: 6,
            apiSummaries: 1,
            subscriptionTranscriptions: 2,
            subscriptionSummaries: 1,
        ))
    }

    @Test("Saving writes clamped values")
    func clampedOnSave() throws {
        var cfg = AppConfig()
        cfg.concurrency.apiSummaries = 99
        let text = try withConfigFile { path in
            ConfigManager.save(cfg, to: path)
            return try String(contentsOf: path, encoding: .utf8)
        }
        #expect(text.contains("api_summaries_at_once = 6"))
        #expect(text.contains("api_transcriptions_at_once = 2"))
    }
}
