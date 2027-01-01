import Foundation
import Testing
@testable import TranscribeerApp

/// The words a refused request shows. A re-transcribe while the recording
/// job of the meeting runs is not a repeat of the same request.
@MainActor
struct DuplicateJobMessageTests {
    @Test(
        "The same request is already queued; another request waits for the meeting",
        arguments: [
            (QueuedSession.Job.Kind.transcribe, QueuedSession.Job.Kind.transcribe, "Already queued"),
            (.summarize, .summarize, "Already queued"),
            (.recording, .transcribe, "This meeting is still being processed. Try again when it is done."),
        ],
    )
    func message(existing: QueuedSession.Job.Kind, requested: QueuedSession.Job.Kind, expected: String) {
        #expect(PipelineRunner.duplicateMessage(existing: existing, requested: requested) == expected)
    }

    @Test("Re-transcribe during the recording job of the meeting says that it is still processed")
    func retranscribeDuringRecordingJob() async {
        let runner = PipelineRunner()
        let session = URL(fileURLWithPath: "/tmp/duplicate-message-\(UUID().uuidString)")
        runner.enqueueProcessing(QueuedSession(session: session, config: AppConfig(), job: .recording(summarize: true)))

        let result = await runner.transcribeSession(session, config: AppConfig())

        #expect(!result.ok)
        #expect(result.error == "This meeting is still being processed. Try again when it is done.")
        #expect(runner.jobs.count == 1, "nothing new is queued")
        // Take the job out before the scheduler's next turn starts it.
        for job in runner.waitingJobs { runner.remove(job) }
    }
}
