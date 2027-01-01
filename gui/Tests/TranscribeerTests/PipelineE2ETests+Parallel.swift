import Foundation
import os
import Testing
@testable import TranscribeerApp

/// Pipeline gate for parallel jobs: two sessions processed at the same time
/// keep their own progress, text, language, usage and cancel.
///
/// In the `PipelineE2ETests` suite, so it runs serialized with the other
/// tests that swap `CloudTranscriptionService.environment`.
extension PipelineE2ETests {
    /// Text the mock returns for each upload language, and the summary it
    /// writes for a transcript that holds that text.
    private enum Per {
        static let english = "Hello from the English meeting."
        static let hebrew = "Shalom from the Hebrew meeting."
        static let englishSummary = "## Overview\nThe English meeting."
        static let hebrewSummary = "## Overview\nThe Hebrew meeting."
    }

    /// A mock that answers by request content, so each session's result
    /// shows where it came from. `hold` may block a request in flight.
    private static func languageAwareServer(
        hold: (@Sendable (MockOpenAIServer.Request) -> Void)? = nil,
    ) throws -> MockOpenAIServer {
        try MockOpenAIServer { request in
            switch request.path {
            case "/v1/audio/transcriptions":
                hold?(request)
                let hebrew = request.bodyText.contains("name=\"language\"\r\n\r\nhe\r\n")
                return .transcription([(start: 0.5, end: 3, text: hebrew ? Per.hebrew : Per.english)])
            case "/v1/chat/completions":
                if request.bodyText.contains("exactly one sentence") { return .chatStream(Canned.description) }
                return .chatStream(request.bodyText.contains(Per.hebrew) ? Per.hebrewSummary : Per.englishSummary)
            default:
                return .error(404)
            }
        }
    }

    private static func useServer(_ server: MockOpenAIServer) async throws -> AppConfig {
        let baseURL = try await server.start()
        CloudTranscriptionService.environment = .init(
            openAIEndpoint: baseURL.appending(path: "v1/audio/transcriptions"),
            retryPolicy: MockCloud.retryPolicy,
            apiKey: Canned.apiKey,
        )
        var cfg = AppConfig()
        cfg.transcriptionBackend = TranscriptionBackend.openai.rawValue
        cfg.openaiTranscriptionModel = "whisper-1"
        cfg.llmBackend = LLMBackend.ollama.rawValue
        cfg.ollamaHost = baseURL.absoluteString
        return cfg
    }

    private static func stop(_ server: MockOpenAIServer) {
        CloudTranscriptionService.environment = .live
        server.stop()
    }

    /// Wait up to 60 s for `condition`, on the main actor. Returns at once
    /// when it holds, so the wide limit costs time only on a failure.
    private static func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<6_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: - Tests

    @Test("Two sessions at once: each gets its own transcript, summary, language and usage")
    func concurrentSessionsKeepTheirOwnResults() async throws {
        let gate = RequestGate()
        // Hold the first upload so both jobs are in flight together.
        let holdFirst = OneShotFlag()
        let server = try Self.languageAwareServer { _ in
            if holdFirst.take() { gate.hold() }
        }
        defer { Self.stop(server) }
        var english = try await Self.useServer(server)
        english.language = "en"
        english.llmModel = "model-en"
        var hebrew = english
        hebrew.language = "he"
        hebrew.llmModel = "model-he"

        let sessionA = try Self.makeSession(from: "en_two_source_call")
        let sessionB = try Self.makeSession(from: "en_single_standup")
        defer {
            Self.remove(sessionA)
            Self.remove(sessionB)
        }

        let runner = PipelineRunner()
        async let runA: Void = runner.processSession(sessionA, config: english, summarize: true)
        async let runB: Void = runner.processSession(sessionB, config: hebrew, summarize: true)

        await gate.waitForRequest()
        let bothStarted = await Self.waitUntil {
            runner.transcriptionRun(for: sessionA)?.cloudBackendName != nil
                && runner.transcriptionRun(for: sessionB)?.cloudBackendName != nil
        }
        #expect(bothStarted, "both transcriptions run at the same time")
        #expect(runner.runningJobs.count == 2)
        #expect(runner.processingSummary == "Processing 2 meetings")
        #expect(runner.transcriptionProgress == nil, "no single progress value for two jobs")
        // Session A has two sources, session B one mixed file: their
        // progress values must not mix.
        #expect(runner.transcriptionRun(for: sessionA)?.sysProgress != nil)
        #expect(runner.transcriptionRun(for: sessionB)?.sysProgress == nil)
        #expect(runner.transcriptionRun(for: sessionA) !== runner.transcriptionRun(for: sessionB))
        gate.release()
        _ = await (runA, runB)

        let transcriptA = try Self.read(sessionA, "transcript.txt")
        let transcriptB = try Self.read(sessionB, "transcript.txt")
        #expect(transcriptA.contains(Per.english) && !transcriptA.contains(Per.hebrew))
        #expect(transcriptB.contains(Per.hebrew) && !transcriptB.contains(Per.english))
        #expect(try Self.read(sessionA, "summary.md") == Per.englishSummary)
        #expect(try Self.read(sessionB, "summary.md") == Per.hebrewSummary)
        let detailA = SessionManager.sessionDetail(sessionA)
        let detailB = SessionManager.sessionDetail(sessionB)
        #expect(detailA.language == "en")
        #expect(detailB.language == "he")
        #expect(detailA.summarizationUsage?.model == "model-en")
        #expect(detailB.summarizationUsage?.model == "model-he")
        #expect(runner.jobs.isEmpty)
    }

    @Test("Cancel one of two running jobs: the other finishes")
    func cancelOneOfSeveral() async throws {
        let gate = RequestGate()
        // Hold every upload of the Hebrew session until released.
        let server = try Self.languageAwareServer { request in
            if request.bodyText.contains("name=\"language\"\r\n\r\nhe\r\n") { gate.hold() }
        }
        defer { Self.stop(server) }
        var english = try await Self.useServer(server)
        english.language = "en"
        var hebrew = english
        hebrew.language = "he"

        let kept = try Self.makeSeededSession()
        let cancelled = try Self.makeSeededSession()
        defer {
            Self.remove(kept)
            Self.remove(cancelled)
        }

        let runner = PipelineRunner()
        let cancelledRun = Task { await runner.transcribeSession(cancelled, config: hebrew) }
        await gate.waitForRequest()
        let keptRun = Task { await runner.transcribeSession(kept, config: english) }
        #expect(await Self.waitUntil { runner.runningJobs.count == 2 })

        runner.cancelProcessing(cancelled)
        let cancelledResult = await cancelledRun.value
        gate.release()
        let keptResult = await keptRun.value

        #expect(cancelledResult.error == PipelineRunner.cancelledError)
        #expect(keptResult.ok, "\(keptResult.error)")
        try Self.expectOldTranscript(cancelled)
        #expect(try Self.read(kept, "transcript.txt").contains(Per.english))
        #expect(runner.jobs.isEmpty)
    }

    @Test("A job on this Mac waits for the recording while a cloud job runs")
    func localJobWaitsForRecording() async throws {
        let server = try Self.languageAwareServer()
        defer { Self.stop(server) }
        var cloud = try await Self.useServer(server)
        cloud.language = "en"
        var local = cloud
        local.transcriptionBackend = TranscriptionBackend.whisperkit.rawValue

        let cloudSession = try Self.makeSeededSession()
        let localSession = try Self.makeSeededSession()
        defer {
            Self.remove(cloudSession)
            Self.remove(localSession)
        }

        let runner = PipelineRunner()
        runner.state = .recording(startTime: Date())
        let localRun = Task { await runner.transcribeSession(localSession, config: local) }
        let cloudResult = await runner.transcribeSession(cloudSession, config: cloud)

        #expect(cloudResult.ok, "\(cloudResult.error)")
        let waiting = try #require(runner.waitingJobs.first)
        #expect(Self.samePath(waiting.session, localSession))
        #expect(waiting.blockReason == .recording)
        #expect(runner.state.isRecording, "processing never takes the recording's state")

        runner.remove(waiting)
        #expect(await localRun.value.error == PipelineRunner.cancelledError)
        try Self.expectOldTranscript(localSession)
    }

    private static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        PipelineRunner.samePath(lhs, rhs)
    }
}

/// True for the first caller only. Safe on the server's queue.
private final class OneShotFlag: Sendable {
    private let taken = OSAllocatedUnfairLock(initialState: false)

    func take() -> Bool {
        taken.withLock { wasTaken in
            defer { wasTaken = true }
            return !wasTaken
        }
    }
}
