import Foundation
import LLM

/// Retry of a summary call with an API key: a 429, a 5xx or a lost
/// connection is tried again with `CloudRetryPolicy` backoff, but only
/// before any text arrived. A retry after text would show the start of the
/// summary twice, and the user would pay for it twice.
enum SummaryRetry {
    /// Only the API backends retry. Ollama runs on this Mac, and a
    /// subscription tool reports its own limits.
    static func applies(to backend: LLMBackend) -> Bool {
        switch backend.auth {
        case .apiKey, .gcloudADC: true
        case .localEndpoint, .subscriptionCLI: false
        }
    }

    static func isTransient(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return CloudRetryPolicy.transientURLErrorCodes.contains(urlError.code)
        }
        if let status = httpStatus(of: error) {
            return status == 429 || (500...599).contains(status)
        }
        return false
    }

    /// Short, content-free reason for logs and the error text.
    static func reason(for error: Error) -> String {
        if let status = httpStatus(of: error) { return "HTTP \(status)" }
        return CloudRetryPolicy.reason(for: error)
    }

    private static func httpStatus(of error: Error) -> Int? {
        guard case let .badResponseCode(status) = error as? LLM.OpenAICompatibleAPI.OpenAIError else { return nil }
        return status
    }

    /// Run `operation` and retry it by the rules above. The operation calls
    /// its `textArrived` argument when the first text comes in; from then on
    /// a failure is final.
    @MainActor
    static func run<T: Sendable>(
        backend: LLMBackend,
        policy: CloudRetryPolicy = CloudRetryPolicy(),
        sleep: @escaping CloudRetryPolicy.Sleeper = CloudRetryPolicy.taskSleep,
        onRetry: (CloudRetryPolicy.RetryEvent) -> Void = { _ in },
        operation: (_ textArrived: () -> Void) async throws -> T,
    ) async throws -> T {
        var sawText = false
        var retries = 0
        do {
            return try await policy.run(
                sleep: sleep,
                isRetryable: { !sawText && applies(to: backend) && isTransient($0) },
                reason: { reason(for: $0) },
                onRetry: { event in
                    retries += 1
                    onRetry(event)
                },
                operation: { try await operation { sawText = true } },
            )
        } catch {
            guard retries > 0, !sawText, isTransient(error) else { throw error }
            throw Failure(reason: reason(for: error), attempts: retries + 1)
        }
    }

    /// The service kept failing after every retry.
    struct Failure: LocalizedError, Equatable {
        let reason: String
        let attempts: Int

        var errorDescription: String? {
            "The summary service is busy or unreachable (\(reason)). Tried \(attempts) times. Try again later."
        }
    }
}
