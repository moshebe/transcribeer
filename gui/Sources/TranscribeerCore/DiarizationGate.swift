import Foundation

/// Lets one speaker separation run at a time in the whole process, in the
/// order the callers came.
///
/// Cloud jobs run in parallel and each one separates the microphone speakers
/// on this Mac at its end. Heavy work on this Mac runs one at a time, so
/// `DiarizationService.diarize` runs its whole body, audio load included,
/// inside this gate: a waiting job holds no audio in memory.
///
/// A waiting caller that is cancelled stops at once with `CancellationError`.
/// A run that fails or is cancelled lets the next caller go.
public actor DiarizationGate {
    public static let shared = DiarizationGate()

    private var isBusy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    public init() {}

    /// Callers waiting for the gate. For tests.
    var waitingCount: Int { waiters.count }

    /// Run `work` when no other run holds the gate.
    public func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        // A cancel can arrive just after the previous run gave the gate to this caller.
        try Task.checkCancellation()
        return try await work()
    }

    private func acquire() async throws {
        guard isBusy else {
            isBusy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Give the gate to the oldest waiter, or open it.
    private func release() {
        guard !waiters.isEmpty else {
            isBusy = false
            return
        }
        waiters.removeFirst().continuation.resume()
    }
}
