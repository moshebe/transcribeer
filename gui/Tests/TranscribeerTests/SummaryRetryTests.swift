import Foundation
import LLM
import Testing
@testable import TranscribeerApp

/// When a summary call is tried again, and when it is not.
@MainActor
struct SummaryRetryTests {
    private typealias HTTPError = LLM.OpenAICompatibleAPI.OpenAIError

    private static let fast = CloudRetryPolicy(maxAttempts: 4, baseDelay: 0.001, maxDelay: 0.001, maxRetryAfter: 0)

    /// Fails with `errors` in turn, then returns "done". Calls `textArrived`
    /// before the failure numbers in `textBefore`.
    private final class FakeCall {
        var errors: [Error]
        var textBefore: Set<Int> = []
        var calls = 0

        init(errors: [Error]) {
            self.errors = errors
        }

        func attempt(_ textArrived: () -> Void) throws -> String {
            calls += 1
            if textBefore.contains(calls) { textArrived() }
            guard errors.isEmpty else { throw errors.removeFirst() }
            return "done"
        }
    }

    private func run(_ call: FakeCall, backend: LLMBackend = .openai) async throws -> String {
        try await SummaryRetry.run(backend: backend, policy: Self.fast, sleep: { _ in }) { textArrived in
            try call.attempt(textArrived)
        }
    }

    @Test("A 429, a 5xx and a lost connection are tried again", arguments: [
        HTTPError.badResponseCode(429) as Error,
        HTTPError.badResponseCode(500),
        HTTPError.badResponseCode(503),
        URLError(.networkConnectionLost),
        URLError(.timedOut),
    ])
    func transientErrorsRetry(error: Error) async throws {
        let call = FakeCall(errors: [error, error])
        #expect(try await run(call) == "done")
        #expect(call.calls == 3)
    }

    @Test("A client error fails at once", arguments: [
        HTTPError.badResponseCode(400) as Error,
        HTTPError.badResponseCode(401),
        URLError(.cancelled),
        SummarizationError.missingAPIKey("openai", "OPENAI_API_KEY"),
    ])
    func clientErrorsDoNotRetry(error: Error) async {
        let call = FakeCall(errors: [error])
        await #expect(throws: (any Error).self) { _ = try await run(call) }
        #expect(call.calls == 1)
    }

    @Test("No retry once text arrived")
    func noRetryAfterText() async {
        let call = FakeCall(errors: [URLError(.networkConnectionLost)])
        call.textBefore = [1]
        await #expect(throws: URLError.self) { _ = try await run(call) }
        #expect(call.calls == 1)
    }

    @Test("Ollama and subscription tools are not retried", arguments: [
        LLMBackend.ollama,
        .claudeSubscription,
        .codexSubscription,
        .cursorSubscription,
    ])
    func onlyAPIBackendsRetry(backend: LLMBackend) async {
        let call = FakeCall(errors: [HTTPError.badResponseCode(503)])
        await #expect(throws: (any Error).self) { _ = try await run(call, backend: backend) }
        #expect(call.calls == 1)
    }

    @Test("Anthropic and Gemini API summaries are retried", arguments: [LLMBackend.anthropic, .gemini])
    func otherAPIBackendsRetry(backend: LLMBackend) async throws {
        let call = FakeCall(errors: [HTTPError.badResponseCode(529)])
        #expect(try await run(call, backend: backend) == "done")
        #expect(call.calls == 2)
    }

    @Test("After the last attempt the error says what failed and how often")
    func exhaustedAttempts() async {
        let call = FakeCall(errors: Array(repeating: HTTPError.badResponseCode(429), count: 4))
        await #expect(throws: SummaryRetry.Failure(reason: "HTTP 429", attempts: 4)) { _ = try await run(call) }
        #expect(call.calls == 4)
        let text = SummaryRetry.Failure(reason: "HTTP 429", attempts: 4).localizedDescription
        #expect(text.contains("HTTP 429") && text.contains("Tried 4 times"))
    }
}
