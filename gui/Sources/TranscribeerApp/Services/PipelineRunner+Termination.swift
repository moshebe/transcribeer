import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "PipelineRunner")

// MARK: - Quit

extension PipelineRunner {
    /// Stop the recording for an app quit and return when it is safe to
    /// exit: the capture files are closed and `runRecording` has handled the
    /// `.interrupted` result (it writes `endedAt` and logs to `run.log`).
    /// When the mix already runs, return at once and write `endedAt` here.
    /// Returns `false` when `timeout` passed first.
    func stopForTermination(timeout: Duration) async -> Bool {
        recordingNotes.flush()
        let session = currentSession
        let startedAt: Date? = if case let .recording(startTime) = state { startTime } else { nil }
        return await Self.stopForTermination(
            timeout: timeout,
            stopCapture: { await CaptureService.stopForTermination(timeout: $0) },
            recordingHandled: recordingHandled,
            markEnded: { endedAt in
                guard let session, let startedAt else { return }
                SessionManager.setRecordingTimes(session, startedAt: startedAt, endedAt: endedAt)
                SessionLogger(logPath: session.appendingPathComponent("run.log"))
                    .log("quit during the mix; launch recovery mixes again")
            },
        )
    }

    /// The order of a quit stop, with its effects passed in for tests.
    /// `timeout` covers both waits together.
    static func stopForTermination(
        timeout: Duration,
        stopCapture: (Duration) async -> CaptureService.TerminationStop,
        recordingHandled: OneShotSignal?,
        markEnded: (Date) -> Void,
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let stop = await stopCapture(timeout)
        logger.info("quit stop: \(String(describing: stop), privacy: .public)")
        switch stop {
        case .notRecording:
            return true
        case let .mixing(stoppedAt):
            markEnded(stoppedAt)
            return true
        case .timedOut:
            return false
        case .filesClosed:
            guard let recordingHandled else { return true }
            let remaining = max(.zero, clock.now.duration(to: deadline))
            return await recordingHandled.wait(timeout: remaining)
        }
    }
}
