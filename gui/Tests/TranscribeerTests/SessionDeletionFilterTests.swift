import Foundation
import Testing
@testable import TranscribeerApp

struct SessionDeletionFilterTests {
    private static let a = URL(fileURLWithPath: "/tmp/sessions/a")
    private static let b = URL(fileURLWithPath: "/tmp/sessions/b")
    private static let c = URL(fileURLWithPath: "/tmp/sessions/c")

    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let targets: [URL]
        let inUse: Set<URL>
        let deletable: [URL]
        let skipped: [URL]
        var testDescription: String { name }
    }

    @Test("Split keeps sessions in use out of the delete", arguments: [
        Case(name: "none in use", targets: [a, b], inUse: [], deletable: [a, b], skipped: []),
        Case(name: "some in use", targets: [a, b, c], inUse: [b], deletable: [a, c], skipped: [b]),
        Case(name: "all in use", targets: [a, b], inUse: [a, b], deletable: [], skipped: [a, b]),
        Case(name: "single in use", targets: [a], inUse: [a], deletable: [], skipped: [a]),
        Case(name: "mixed multi-select", targets: [c, a, b], inUse: [a, c], deletable: [b], skipped: [c, a]),
        Case(name: "empty", targets: [], inUse: [a], deletable: [], skipped: []),
    ])
    func split(_ testCase: Case) {
        let result = SessionDeletionFilter.split(testCase.targets) { testCase.inUse.contains($0) }
        #expect(result.deletable == testCase.deletable)
        #expect(result.inUse == testCase.skipped)
    }

    @Test("Skipped message", arguments: [
        (0, nil),
        (1, "1 session in use was not deleted."),
        (3, "3 sessions in use were not deleted."),
    ] as [(Int, String?)])
    func skippedMessage(count: Int, expected: String?) {
        #expect(SessionDeletionFilter.skippedMessage(count: count) == expected)
    }
}

@MainActor
struct SessionInUseTests {
    private let session = URL(fileURLWithPath: "/tmp/sessions/in-use")
    private let other = URL(fileURLWithPath: "/tmp/sessions/other")

    private func job(_ session: URL) -> ProcessingJob {
        let item = QueuedSession(session: session, config: AppConfig(), job: .recording(summarize: false))
        return ProcessingJob(item: item, order: 0)
    }

    @Test("An idle runner uses no session")
    func idle() {
        #expect(!PipelineRunner().isSessionInUse(session))
    }

    @Test("A queued session is in use")
    func queued() {
        let runner = PipelineRunner()
        runner.jobs = [job(session)]
        #expect(runner.isSessionInUse(session))
        #expect(!runner.isSessionInUse(other))
    }

    @Test("A session in the recording lane is in use")
    func recording() {
        let runner = PipelineRunner()
        runner.recordingLaneSessions = [session]
        #expect(runner.isSessionInUse(session))
        #expect(!runner.isSessionInUse(other))
    }

    @Test("A session processed now is in use")
    func processing() {
        let runner = PipelineRunner()
        let running = job(session)
        running.phase = .running
        runner.jobs = [running]
        #expect(runner.isSessionInUse(session))
    }

    @Test("Sessions transcribed or summarized from History are in use")
    func historyRuns() {
        let runner = PipelineRunner()
        let transcribing = job(session)
        transcribing.isTranscribing = true
        let summarizing = job(other)
        summarizing.isSummarizing = true
        runner.jobs = [transcribing, summarizing]
        #expect(runner.isSessionInUse(session))
        #expect(runner.isSessionInUse(other))
    }

    @Test("A path with a trailing slash matches")
    func pathForms() {
        let runner = PipelineRunner()
        runner.jobs = [job(URL(fileURLWithPath: "/tmp/sessions/in-use/", isDirectory: true))]
        #expect(runner.isSessionInUse(session))
    }
}

struct SessionDeletionConfirmTextTests {
    @Test(arguments: [
        ([], "Delete session?"),
        (["Standup"], "Delete \"Standup\"?"),
        (["A", "B", "C"], "Delete 3 sessions?"),
    ] as [([String], String)])
    func title(names: [String], expected: String) {
        #expect(SessionDeletionFilter.confirmTitle(names: names) == expected)
    }

    @Test func messageUsesOneTermForOneAndMany() {
        let one = SessionDeletionFilter.confirmMessage(count: 1)
        let many = SessionDeletionFilter.confirmMessage(count: 2)
        #expect(one.hasPrefix("The session folder"))
        #expect(many.hasPrefix("The 2 session folders"))
        #expect(one.hasSuffix("moved to the Trash."))
        #expect(many.hasSuffix("moved to the Trash."))
    }

    @Test func finderLabelIsShowInFinder() {
        #expect(FinderReveal.label == "Show in Finder")
    }
}
