import Foundation
import os
import Testing
import enum TranscribeerCore.TranscriptFormatter
@testable import TranscribeerApp

/// Pipeline gate: a session folder with real audio goes through the real
/// post-recording pipeline (`PipelineRunner.processSession`: cloud
/// transcription → summary → files on disk) against a local mock of the
/// OpenAI API. Only the network peer is fake; chunking, upload, retry,
/// merge, formatting, summary streaming and metadata writes are app code.
///
/// Serialized because the tests swap `CloudTranscriptionService.environment`.
@MainActor
@Suite(.serialized)
struct PipelineE2ETests {
    static let apiKey = Canned.apiKey
    static let segmentText = Canned.segmentText
    static let summary = Canned.summary
    static let description = Canned.description

    // MARK: - Tests

    @Test("Two-source session: transcript, summary, description and metadata land on disk")
    func dualSourceSessionProducesArtifacts() async throws {
        let mock = try await MockCloud(failFirstTranscriptions: 0)
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let runner = PipelineRunner()
        await runner.processSession(session, config: mock.config, summarize: true)

        #expect(runner.state == .done(sessionPath: session.path, outcome: .summaryReady))

        // transcript.txt: one line per source, mic labelled "You", system "Them".
        let transcript = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        let lines = TranscriptFormatter.parse(transcript)
        #expect(lines.map(\.speaker) == ["You", "Them"])
        #expect(lines.allSatisfy { $0.text == Self.segmentText })

        // summary.md and description.txt hold what the LLM streamed.
        let summary = try String(contentsOf: session.appendingPathComponent("summary.md"), encoding: .utf8)
        #expect(summary == Self.summary)
        let description = try String(contentsOf: session.appendingPathComponent("description.txt"), encoding: .utf8)
        #expect(description == Self.description)

        // meta.json, read the way the History view reads it.
        let detail = SessionManager.sessionDetail(session)
        #expect(detail.language == "en")
        #expect(detail.transcriptionUsage?.backend == "openai")
        #expect(detail.transcriptionUsage?.model == "whisper-1")
        #expect((detail.transcriptionUsage?.audioSeconds ?? 0) > 10)
        #expect(detail.summarizationUsage?.backend == "ollama")
        #expect(detail.summarizationUsage?.model == "mock-llm")
        #expect(detail.summarizationUsage?.inputTokens == 120, "usage from the stream's last event")
        #expect(detail.summarizationUsage?.outputTokens == 30)

        // outline.json from the outline call, which gave the description too.
        let outline = try #require(detail.outline)
        #expect(outline.status == .fresh)
        #expect(outline.outline.topics.map(\.title) == ["Quarterly budget"])
        #expect(outline.outline.model == "mock-llm")

        // What reached the "API": one upload per source, then summary + outline.
        let uploads = mock.server.requests.filter { $0.path == "/v1/audio/transcriptions" }
        #expect(uploads.count == 2)
        for upload in uploads {
            #expect(upload.header("Authorization") == "Bearer \(Self.apiKey)")
            #expect(upload.bodyText.contains("name=\"model\"\r\n\r\nwhisper-1\r\n"))
            #expect(upload.bodyText.contains("name=\"language\"\r\n\r\nen\r\n"))
        }
        let chats = mock.server.requests.filter { $0.path == "/v1/chat/completions" }
        #expect(chats.count == 2)
        let summaryRequest = try #require(chats.first)
        #expect(summaryRequest.bodyText.contains(Self.segmentText), "the summary prompt carries the transcript")
        #expect(summaryRequest.bodyText.contains("\"mock-llm\""))

        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("transcription done"))
        #expect(log.contains("summarization done"))
    }

    @Test("Enabled subtitle formats are written next to the transcript")
    func subtitleFilesAreWhenEnabled() async throws {
        var mock = try await MockCloud(failFirstTranscriptions: 0)
        defer { mock.stop() }
        mock.config.integrations.exportFormats = ["srt", "vtt"]
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        await PipelineRunner().processSession(session, config: mock.config, summarize: false)

        let srt = try String(contentsOf: session.appendingPathComponent("transcript.srt"), encoding: .utf8)
        let vtt = try String(contentsOf: session.appendingPathComponent("transcript.vtt"), encoding: .utf8)
        #expect(srt.hasPrefix("1\n00:00:"))
        #expect(srt.contains("] \(Self.segmentText)"))
        #expect(vtt.hasPrefix("WEBVTT\n"))
        #expect(vtt.contains(Self.segmentText))
        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("subtitles: wrote transcript.srt"))
    }

    @Test("Only the enabled subtitle format is written; none when the list is empty")
    func subtitleFilesFollowConfig() async throws {
        var mock = try await MockCloud(failFirstTranscriptions: 0)
        defer { mock.stop() }
        let off = try Self.makeSession(from: "en_two_source_call")
        let one = try Self.makeSession(from: "en_two_source_call")
        defer {
            try? FileManager.default.removeItem(at: off.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: one.deletingLastPathComponent())
        }

        await PipelineRunner().processSession(off, config: mock.config, summarize: false)
        mock.config.integrations.exportFormats = ["vtt"]
        await PipelineRunner().processSession(one, config: mock.config, summarize: false)

        func has(_ session: URL, _ name: String) -> Bool {
            FileManager.default.fileExists(atPath: session.appendingPathComponent(name).path)
        }
        #expect(has(off, "transcript.txt"))
        #expect(!has(off, "transcript.srt") && !has(off, "transcript.vtt"))
        #expect(has(one, "transcript.vtt") && !has(one, "transcript.srt"))
    }

    @Test("Re-transcribing with a format turned off removes that old subtitle file")
    func disabledSubtitleFormatLosesOldFile() async throws {
        var mock = try await MockCloud(failFirstTranscriptions: 0)
        defer { mock.stop() }
        mock.config.integrations.exportFormats = ["srt", "vtt"]
        let session = try Self.makeSession(from: "en_two_source_call")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }
        await PipelineRunner().processSession(session, config: mock.config, summarize: false)
        let srt = session.appendingPathComponent("transcript.srt")
        #expect(FileManager.default.fileExists(atPath: srt.path))

        mock.config.integrations.exportFormats = ["vtt"]
        let result = await PipelineRunner().transcribeSession(session, config: mock.config)

        #expect(result.ok, "\(result.error)")
        #expect(!FileManager.default.fileExists(atPath: srt.path))
        #expect(FileManager.default.fileExists(atPath: session.appendingPathComponent("transcript.vtt").path))
        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("subtitles: removed transcript.srt"))
    }

    @Test("A chunk that fails twice with HTTP 503 is retried and the transcript is written")
    func chunkRetriesAfterTwoFailures() async throws {
        let mock = try await MockCloud(failFirstTranscriptions: 2)
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_single_standup")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let runner = PipelineRunner()
        await runner.processSession(session, config: mock.config, summarize: false)

        #expect(runner.state == .done(sessionPath: session.path, outcome: .transcriptReady))
        let uploads = mock.server.requests.filter { $0.path == "/v1/audio/transcriptions" }
        #expect(uploads.count == 3, "two failed attempts, then one that succeeds")
        let transcript = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
        let lines = TranscriptFormatter.parse(transcript)
        #expect(lines.map(\.speaker) == ["Speaker"])
        #expect(lines.first?.text == Self.segmentText)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("summary.md").path))
        #expect(mock.server.requests.allSatisfy { $0.path != "/v1/chat/completions" })
    }

    @Test("A chunk that keeps failing ends in the error state with no transcript")
    func chunkFailsAfterAllAttempts() async throws {
        let attempts = MockCloud.retryPolicy.maxAttempts
        let mock = try await MockCloud(failFirstTranscriptions: attempts)
        defer { mock.stop() }
        let session = try Self.makeSession(from: "en_single_standup")
        defer { try? FileManager.default.removeItem(at: session.deletingLastPathComponent()) }

        let runner = PipelineRunner()
        await runner.processSession(session, config: mock.config, summarize: true)

        guard case let .error(message) = runner.state else {
            Issue.record("expected the error state, got \(runner.state)")
            return
        }
        #expect(message.contains("HTTP 503"))
        #expect(mock.server.requests.count == attempts, "no summary call after a failed transcription")
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("transcript.txt").path))
        let log = try String(contentsOf: session.appendingPathComponent("run.log"), encoding: .utf8)
        #expect(log.contains("Transcription failed"))
    }

    // MARK: - Helpers

    /// A new session folder (made by `SessionManager.newSession`, as a
    /// recording would) holding the audio files of a speech fixture.
    static func makeSession(from fixture: String) throws -> URL {
        let sessionsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-pipeline-e2e-\(UUID().uuidString)", isDirectory: true)
        let session = SessionManager.newSession(sessionsDir: sessionsDir.path)
        let source = E2EPaths.fixtures.appendingPathComponent(fixture, isDirectory: true)
        for name in ["audio.m4a", "audio.mic.m4a", "audio.sys.m4a", "timing.json"] {
            let file = source.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            try FileManager.default.copyItem(at: file, to: session.appendingPathComponent(name))
        }
        return session
    }
}

/// What the mock API answers. Not on the main actor: the server handler
/// runs on its own queue.
enum Canned {
    static let apiKey = "e2e-test-key"
    static let segmentText = "Hello from the mock transcription."
    static let summary = """
        ## Overview
        The team reviewed the quarterly budget.

        ## Action items
        - Send the budget before Friday.
        """
    static let description = "The team reviewed the quarterly budget."
    /// The outline reply: one topic inside the 3-second transcript, and
    /// the description, so no separate description call runs.
    static let outline = """
        {"description": "The team reviewed the quarterly budget.",
         "topics": [{"title": "Quarterly budget", "start_seconds": 0, "end_seconds": 3}],
         "decisions": [], "action_items": [], "keywords": ["budget"], "suggested_tags": []}
        """
}

/// The mock server plus the cloud seam pointed at it. `stop()` restores
/// the live environment.
@MainActor
struct MockCloud {
    typealias Reply = @Sendable () -> MockOpenAIServer.Response

    static let retryPolicy = CloudRetryPolicy(maxAttempts: 4, baseDelay: 0.01, maxDelay: 0.05, maxRetryAfter: 0.05)

    let server: MockOpenAIServer
    var config: AppConfig

    /// `transcription`, `summary`, `description` and `outline` replace the canned
    /// answer of that call (after the first `failFirstTranscriptions`
    /// uploads fail). A reply may block to hold a request in flight.
    init(
        failFirstTranscriptions: Int = 0,
        transcription: Reply? = nil,
        summary: Reply? = nil,
        description: Reply? = nil,
        outline: Reply? = nil,
    ) async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        server = try MockOpenAIServer { request in
            switch request.path {
            case "/v1/audio/transcriptions":
                let call = calls.withLock { count in
                    count += 1
                    return count
                }
                guard call > failFirstTranscriptions else { return .error(503) }
                return transcription?() ?? .transcription([(start: 0.5, end: 3, text: Canned.segmentText)])
            case "/v1/chat/completions":
                // The description call uses `SummarizationService.descriptionPrompt`,
                // the outline call `SessionOutlineWriter.prompt`.
                if request.bodyText.contains("You make an outline of a meeting") {
                    return outline?() ?? .chatStream(Canned.outline)
                }
                return request.bodyText.contains("exactly one sentence")
                    ? description?() ?? .chatStream(Canned.description)
                    : summary?() ?? .chatStream(Canned.summary)
            default:
                return .error(404)
            }
        }
        let baseURL = try await server.start()

        CloudTranscriptionService.environment = .init(
            openAIEndpoint: baseURL.appending(path: "v1/audio/transcriptions"),
            retryPolicy: Self.retryPolicy,
            apiKey: Canned.apiKey,
        )

        var cfg = AppConfig()
        cfg.language = "en"
        cfg.transcriptionBackend = TranscriptionBackend.openai.rawValue
        cfg.openaiTranscriptionModel = "whisper-1"
        // The Ollama backend is an OpenAI-compatible client with a base URL
        // from config, so the summary needs no seam.
        cfg.llmBackend = LLMBackend.ollama.rawValue
        cfg.llmModel = "mock-llm"
        cfg.ollamaHost = baseURL.absoluteString
        config = cfg
    }

    func stop() {
        CloudTranscriptionService.environment = .live
        server.stop()
    }
}

/// Folders under `tests/e2e` in the repository.
enum E2EPaths {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // TranscribeerTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // gui
        .deletingLastPathComponent() // repository root
        .appendingPathComponent("tests/e2e", isDirectory: true)
    /// Speech fixtures (audio + expected text).
    static let fixtures = root.appendingPathComponent("fixtures", isDirectory: true)
    /// Pinned session folders written by older app versions.
    static let sessions = root.appendingPathComponent("sessions", isDirectory: true)
}
