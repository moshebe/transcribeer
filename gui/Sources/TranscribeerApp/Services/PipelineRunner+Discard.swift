import Foundation

// MARK: - Discard

extension PipelineRunner {
    /// Stop the running recording and move its session to the Trash, with no
    /// processing. The recording page asks the user first.
    func discardRecording() {
        guard state.isRecording, let session = currentSession else { return }
        discardRequestedSession = session
        stopRecording()
    }

    /// Move `session` to the Trash when the user discarded it. Returns true
    /// when it did, so the caller skips the hand-off to the queue.
    func discardIfRequested(_ session: URL, logger: SessionLogger) -> Bool {
        guard discardRequestedSession == session else { return false }
        discardRequestedSession = nil
        // The start-time calendar match must not write into the Trash.
        calendarStartTask?.cancel()
        logger.log("recording discarded by the user")
        // Move to the Trash, not delete: the user can still get it back.
        if !SessionManager.deleteSession(session) {
            logger.log("discard: could not move the session to the Trash")
        }
        return true
    }
}
