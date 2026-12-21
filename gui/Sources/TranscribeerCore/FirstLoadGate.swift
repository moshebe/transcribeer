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
    /// The first load in flight for a key; other callers wait on it. Its value says if the load succeeded.
    private var pending: [String: Task<Bool, Never>] = [:]

    public init() {}

    public func run<T: Sendable>(
        key: String,
        _ load: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        while !warmed.contains(key) {
            if let first = pending[key] {
                // An `await` on a finished task does not suspend, so the first caller may not
                // have run again yet. Record the outcome here; a loop that waits for the first
                // caller to clear `pending` would spin and never release the actor.
                let succeeded = await first.value
                if pending[key] == first { pending[key] = nil }
                if succeeded { warmed.insert(key) }
                // After a failure, the next caller through the loop takes over as the first load.
                continue
            }
            let attempt = Task { try await load() }
            let outcome = Task {
                do {
                    _ = try await attempt.value
                    return true
                } catch {
                    return false
                }
            }
            pending[key] = outcome
            // A waiter may already have cleared this entry and started a new first load.
            defer { if pending[key] == outcome { pending[key] = nil } }
            let value = try await attempt.value
            warmed.insert(key)
            return value
        }
        return try await load()
    }
}
