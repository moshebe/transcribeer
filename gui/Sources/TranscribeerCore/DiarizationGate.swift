import Foundation

/// Lets one speaker separation run at a time in the whole process, in the
/// order the callers came, and none start while a recording runs.
///
/// Cloud jobs run in parallel and each one separates the microphone speakers
/// on this Mac at its end. Heavy work on this Mac runs one at a time and
/// waits while a recording runs, so `DiarizationService.diarize` runs its
/// whole body, audio load included, inside this gate: a waiting job holds
/// no audio in memory. A run that started before the recording finishes.
///
/// A waiting caller that is cancelled stops at once with `CancellationError`.
/// A run that fails or is cancelled lets the next caller go.
public actor DiarizationGate {
    public static let shared = DiarizationGate()

    /// What a caller of `run` does now.
    public enum Stage: Sendable, Equatable {
        /// Waits until the recording ends.
        case waitingForRecording
        /// Waits for another separation to end.
        case waitingForTurn
        case running
    }

    /// Told each time the stage of a `run` in this task changes. Set it with
    /// `$stageObserver.withValue` around the call that reaches `run`.
    @TaskLocal public static var stageObserver: (@Sendable (Stage) -> Void)?

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
        let observer: (@Sendable (Stage) -> Void)?
    }

    private var isBusy = false
    private var isRecording = false
    /// The newest `setRecording` call; an older one that arrives late is ignored.
    private var recordingRevision = 0
    private var waiters: [Waiter] = []

    public init() {}

    /// Callers waiting for the gate. For tests.
    var waitingCount: Int { waiters.count }

    /// `true` while a recording runs. For tests.
    var isPausedForRecording: Bool { isRecording }

    /// Stop new runs while a recording runs (`true`); let them go when it
    /// ends (`false`). `revision` must grow with each call.
    public func setRecording(_ active: Bool, revision: Int) {
        guard revision > recordingRevision else { return }
        recordingRevision = revision
        guard active != isRecording else { return }
        isRecording = active
        let stage = waitingStage
        for waiter in waiters { waiter.observer?(stage) }
        if !active { startNext() }
    }

    /// Run `work` when no other run holds the gate and no recording runs.
    public func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        let observer = Self.stageObserver
        try await acquire(observer: observer)
        defer { release() }
        // A cancel can arrive just after the gate was given to this caller.
        try Task.checkCancellation()
        observer?(.running)
        return try await work()
    }

    private var waitingStage: Stage { isRecording ? .waitingForRecording : .waitingForTurn }

    private func acquire(observer: (@Sendable (Stage) -> Void)?) async throws {
        guard isBusy || isRecording else {
            isBusy = true
            return
        }
        observer?(waitingStage)
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation, observer: observer))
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

    private func release() {
        isBusy = false
        startNext()
    }

    /// Give the gate to the oldest waiter when it is free and no recording runs.
    private func startNext() {
        guard !isBusy, !isRecording, !waiters.isEmpty else { return }
        isBusy = true
        waiters.removeFirst().continuation.resume()
    }
}
