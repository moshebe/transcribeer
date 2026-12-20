import Foundation

/// Runs the first load for a key on its own; later loads for that key run in parallel.
///
/// Loading WhisperKit downloads any missing tokenizer files into a shared cache
/// folder. Several instances loading at once on a cold cache (mic + system audio,
/// each with up to 3 instances) race on the same files: one moves
/// `tokenizer_config.json` into place and the others fail mid-move, or come back
/// with "Tokenizer configuration is missing". Once one load has succeeded the
/// cache is warm, so the rest can safely run concurrently.
public actor FirstLoadGate {
    public static let shared = FirstLoadGate()

    /// Keys whose first load succeeded.
    private var warmed: Set<String> = []
    /// The first load in flight for a key; other callers wait on it.
    private var pending: [String: Task<Void, Never>] = [:]

    public init() {}

    public func run<T: Sendable>(
        key: String,
        _ load: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        while !warmed.contains(key) {
            if let first = pending[key] {
                // Wait, then re-check: if the first load failed, one waiter takes over.
                await first.value
                continue
            }
            let attempt = Task { try await load() }
            pending[key] = Task { _ = try? await attempt.value }
            defer { pending[key] = nil }
            let value = try await attempt.value
            warmed.insert(key)
            return value
        }
        return try await load()
    }
}
