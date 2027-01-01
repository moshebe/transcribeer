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
        // The tool would run 1 hour. The limit below only has to prove it
        // was stopped long before that; a short limit fails on a busy runner.
        let executable = try script("cat > /dev/null\nsleep 3600")
        defer { try? FileManager.default.removeItem(at: executable) }

        let started = Date()
        await #expect(throws: SubscriptionCLIError.noOutput(.codex, seconds: 1)) {
            try await drain(executable, idleTimeout: 1)
        }
        #expect(Date().timeIntervalSince(started) < 600, "stopped long before the tool would end")
    }

    /// A Claude Code text line: the stream passes it on only after the
    /// runner counted it as activity.
    private static func textLine(_ text: String) -> String {
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"#
            + #""delta":{"type":"text_delta","text":"\#(text)"}}}"#
    }

    /// An idle clock that moves only when the test sets it, and counts its reads.
    private final class ManualTime: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TimeInterval = 0
        private var reads = 0

        func now() -> TimeInterval {
            lock.withLock {
                reads += 1
                return value
            }
        }

        /// Set the time; returns the reads so far.
        func set(_ seconds: TimeInterval) -> Int {
            lock.withLock {
                value = seconds
                return reads
            }
        }

        var readCount: Int {
            lock.withLock { reads }
        }

        /// Wait until the watchdog read the clock twice after `mark`: it
        /// checked the new time and did not fire, since a watchdog that fires
        /// stops. Gives up after about a minute.
        func waitForTwoChecks(after mark: Int) async {
            for _ in 0..<6_000 where readCount < mark + 2 {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    @Test("Each printed line starts the idle time again")
    func printingToolKeepsRunning() async throws {
        // The idle clock moves only when the test moves it, so a busy machine
        // cannot make a line look late. The tool prints a line, then waits
        // for the test before the next one.
        let gate = FileManager.default.temporaryDirectory.appendingPathComponent("idle-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: gate) }
        let executable = try script("""
            cat > /dev/null
            echo '\(Self.textLine("one"))'
            while [ ! -e "\(gate.path)/next" ]; do sleep 0.05; done
            echo '\(Self.textLine("two"))'
            while [ ! -e "\(gate.path)/end" ]; do sleep 0.05; done
            """)
        defer { try? FileManager.default.removeItem(at: executable) }
        let time = ManualTime()

        let stream = try SubscriptionCLIRunner.stream(
            .claude,
            executable: executable,
            systemPrompt: "prompt",
            userMessage: "transcript",
            model: "default",
            idleTimeout: 2,
            now: time.now,
        )
        var texts: [String] = []
        for try await event in stream {
            guard case let .textDelta(text) = event else { continue }
            texts.append(text)
            if text == "one" {
                // 1.5 s after the start: under the 2 s idle time.
                _ = time.set(1.5)
                FileManager.default.createFile(atPath: gate.appendingPathComponent("next").path, contents: nil)
            } else {
                // 3 s after the start, 1.5 s after line two. Only a restart at
                // each line keeps the tool running now.
                let mark = time.set(3)
                await time.waitForTwoChecks(after: mark)
                FileManager.default.createFile(atPath: gate.appendingPathComponent("end").path, contents: nil)
            }
        }
        #expect(texts == ["one", "two"])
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
