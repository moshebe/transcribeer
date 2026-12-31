import Foundation

// MARK: - Test seam

extension CloudTranscriptionService {
    /// Where OpenAI transcription calls go, how a failed chunk retries, and
    /// which API key is sent.
    ///
    /// The app always runs with `.live`. The pipeline e2e tests swap in a
    /// local mock server, a short backoff and a fake key, so they need no
    /// network, no real key and no Keychain read.
    struct Environment: Sendable {
        var openAIEndpoint: URL
        /// Per-chunk retry policy for transient network / 429 / 5xx failures.
        var retryPolicy: CloudRetryPolicy
        /// Used instead of the Keychain / environment lookup when set.
        var apiKey: String?
        /// The `agy` program for `geminiSubscription`; `nil` searches for it.
        var antigravityExecutable: URL?

        static let live = Self(
            openAIEndpoint: URL(string: "https://api.openai.com/v1/audio/transcriptions")!,
            retryPolicy: CloudRetryPolicy(),
            apiKey: nil,
            antigravityExecutable: nil,
        )
    }

    /// Read on every chunk. Only tests change it.
    static var environment = Environment.live
}
