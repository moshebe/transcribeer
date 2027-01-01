import Foundation
import Testing
@testable import TranscribeerApp

/// Finding 5: the quit stop returns only after `runRecording` handled the
/// `.interrupted` result, so `endedAt` and `run.log` are written before exit.
struct PipelineRunnerTerminationTests {
    @Test("After the files close, the quit waits for runRecording to handle the result")
    func waitsForRecordingHandled() async {
        let handled = OneShotSignal()
        let flag = Flag()
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            flag.set()
            handled.fire()
        }

        let done = await PipelineRunner.stopForTermination(
            timeout: .seconds(5),
            stopCapture: { _ in .filesClosed },
            recordingHandled: handled,
            markEnded: { _ in Issue.record("endedAt is runRecording's job here") },
        )

        #expect(done)
        #expect(flag.isSet, "returned before runRecording handled .interrupted")
    }

    @Test("While the mix runs, the quit writes endedAt itself and returns at once")
    func mixingWritesEndedAt() async {
        let stoppedAt = Date(timeIntervalSince1970: 1_800_000_000)
        var marked: Date?

        // The signal never fires. A quit that waited for it would time out
        // and return false, so `done` proves it returned at once. No wall
        // clock: on a busy machine the main actor alone can take minutes.
        let done = await PipelineRunner.stopForTermination(
            timeout: .seconds(60),
            stopCapture: { _ in .mixing(stoppedAt: stoppedAt) },
            recordingHandled: OneShotSignal(),
            markEnded: { marked = $0 },
        )

        #expect(done)
        #expect(marked == stoppedAt)
    }

    @Test("A timeout or an unhandled result returns false; nothing recording returns true")
    func timeouts() async {
        let timedOut = await PipelineRunner.stopForTermination(
            timeout: .milliseconds(50),
            stopCapture: { _ in .timedOut },
            recordingHandled: OneShotSignal(),
            markEnded: { _ in },
        )
        let neverHandled = await PipelineRunner.stopForTermination(
            timeout: .milliseconds(50),
            stopCapture: { _ in .filesClosed },
            recordingHandled: OneShotSignal(),
            markEnded: { _ in },
        )
        let idle = await PipelineRunner.stopForTermination(
            timeout: .milliseconds(50),
            stopCapture: { _ in .notRecording },
            recordingHandled: nil,
            markEnded: { _ in },
        )
        #expect(!timedOut && !neverHandled && idle)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
