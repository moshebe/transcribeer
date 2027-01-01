import Testing
@testable import TranscribeerApp

struct StatusToastPolicyTests {
    @Test(arguments: [
        ("", nil),
        ("Queued…", nil),
        ("Splitting recording…", nil),
        ("Session moved to Trash.", Duration.seconds(3)),
        ("Exported to notes.md.", Duration.seconds(3)),
        ("Split failed: disk full", Duration.seconds(6)),
        ("Imported 1; 2 failed.", Duration.seconds(6)),
        ("Restore error", Duration.seconds(6)),
    ] as [(String, Duration?)])
    func clearDelay(text: String, expected: Duration?) {
        #expect(StatusToastPolicy.clearDelay(for: text) == expected)
    }

    @Test(arguments: [
        ("Transcription FAILED: x", true),
        ("Some Error", true),
        ("Summary done.", false),
    ])
    func isError(text: String, expected: Bool) {
        #expect(StatusToastPolicy.isError(text) == expected)
    }
}

struct RunResultTextTests {
    @Test("A run the user stopped is not a failure")
    func stopped() {
        let stopped = PipelineRunner.CLIResult(ok: false, error: PipelineRunner.cancelledError)
        #expect(StatusToastPolicy.text(for: stopped, stage: .transcription) == "Transcription stopped.")
        #expect(!StatusToastPolicy.isError(StatusToastPolicy.text(for: stopped, stage: .summarization)))

        let failed = PipelineRunner.CLIResult(ok: false, error: "No API key")
        #expect(StatusToastPolicy.text(for: failed, stage: .summarization) == "Summarization failed: No API key")
    }
}

struct DeletedMessageTests {
    @Test(arguments: [
        (0, [], ""),
        (1, [], "Session moved to Trash."),
        (3, [], "3 sessions moved to Trash."),
        (0, ["A", "B"], "Failed to delete: A, B"),
        (2, ["C"], "2 deleted; failed: C"),
    ] as [(Int, [String], String)])
    func message(deleted: Int, failed: [String], expected: String) {
        #expect(SessionDeletionFilter.deletedMessage(deleted: deleted, failed: failed) == expected)
    }
}
