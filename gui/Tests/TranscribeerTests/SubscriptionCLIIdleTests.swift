import Foundation
import os
import Testing
@testable import TranscribeerApp

/// A subscription tool that stops printing is stopped with a clear error.
struct SubscriptionCLIIdleTests {
    private func script(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("idle-cli-\(UUID().uuidString).sh")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func drain(_ executable: URL, idleTimeout: TimeInterval) async throws {
        let stream = try SubscriptionCLIRunner.stream(
            .codex,
            executable: executable,
            systemPrompt: "prompt",
            userMessage: "transcript",
            model: "default",
            idleTimeout: idleTimeout,
        )
        for try await _ in stream {}
    }

    @Test("A tool that prints nothing is stopped after the idle time")
    func silentToolIsStopped() async throws {
        let executable = try script("cat > /dev/null\nsleep 30")
        defer { try? FileManager.default.removeItem(at: executable) }

        let started = Date()
        await #expect(throws: SubscriptionCLIError.noOutput(.codex, seconds: 1)) {
            try await drain(executable, idleTimeout: 1)
        }
        #expect(Date().timeIntervalSince(started) < 10, "stopped long before the tool would end")
    }

    @Test("Each printed line starts the idle time again")
    func printingToolKeepsRunning() async throws {
        // Prints a line every second for 10 s, longer than the 8 s idle time.
        // The idle time leaves room for a slow process start while the whole
        // suite runs on a busy Mac.
        let executable = try script("cat > /dev/null\nfor i in $(seq 10); do echo '{}'; sleep 1; done")
        defer { try? FileManager.default.removeItem(at: executable) }

        // No text in the output: the run ends as an empty reply, not as a stop.
        await #expect(throws: SubscriptionCLIError.emptyReply(.codex)) {
            try await drain(executable, idleTimeout: 8)
        }
    }

    @Test("Time that the clock does not count, such as sleep, is not idle time")
    func sleepIsNotIdle() async throws {
        let clock = OSAllocatedUnfairLock(initialState: TimeInterval(100))
        let fired = OSAllocatedUnfairLock(initialState: false)
        let watchdog = IdleWatchdog(timeout: 0.1, now: { clock.withLock { $0 } }, onIdle: {
            fired.withLock { $0 = true }
        })
        try await Task.sleep(for: .milliseconds(500))
        #expect(!fired.withLock { $0 })

        clock.withLock { $0 += 1 }
        for _ in 0..<1_200 where !fired.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(fired.withLock { $0 })
        watchdog.stop()
    }

    @Test("Codex prints only at the end, so it gets more time")
    func idleTimePerTool() {
        #expect(SubscriptionCLI.claude.idleTimeout == 300)
        #expect(SubscriptionCLI.cursor.idleTimeout == 300)
        #expect(SubscriptionCLI.codex.idleTimeout == 900)
    }

    @Test("The error says the tool printed nothing and was stopped")
    func errorText() {
        let text = SubscriptionCLIError.noOutput(.claude, seconds: 300).localizedDescription
        #expect(text.contains("printed nothing for 5 minutes"))
        #expect(text.contains("stopped"))
    }
}
