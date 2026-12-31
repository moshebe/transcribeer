import Foundation
import Testing
@testable import TranscribeerApp

struct ShellEnvironmentTests {
    @Test func outputLargerThanPipeBufferDoesNotDeadlock() throws {
        // 1 MB is far above the 64 KB pipe buffer. Before the fix the process
        // blocked on write while the app waited for it to exit.
        let data = try #require(ShellEnvironment.runCapturingOutput(
            executable: "/bin/sh",
            arguments: ["-c", "head -c 1048576 /dev/zero"],
            timeout: 10,
        ))
        #expect(data.count == 1_048_576)
    }

    @Test func slowShellTimesOut() {
        let start = Date()
        let data = ShellEnvironment.runCapturingOutput(
            executable: "/bin/sh",
            arguments: ["-c", "exec sleep 30"],
            timeout: 0.5,
        )
        #expect(data == nil)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func missingExecutableReturnsNil() {
        let data = ShellEnvironment.runCapturingOutput(
            executable: "/nonexistent/shell",
            arguments: [],
            timeout: 1,
        )
        #expect(data == nil)
    }

    @Test func parseSplitsOnFirstEquals() {
        let pairs = ShellEnvironment.parse("A=1\nnoequals\nB=x=y\n\nC=\n")
        #expect(pairs.map(\.key) == ["A", "B", "C"])
        #expect(pairs.map(\.value) == ["1", "x=y", ""])
    }
}
