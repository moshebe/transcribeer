import Foundation
import Observation

@Observable
@MainActor
final class AutoRecordCountdown {
    var secondsRemaining: Int
    @ObservationIgnored var task: Task<Void, Never>?

    /// Longest time the countdown waits for the meeting title before its first
    /// tick. A title read goes through Accessibility, and an app that answers
    /// slowly must not delay the recording; a later title still reaches the
    /// remaining ticks and the start.
    static let titleWaitLimit: Duration = .milliseconds(500)

    @ObservationIgnored private var title: String?
    @ObservationIgnored private var titleRead = false

    init(secondsRemaining: Int) {
        self.secondsRemaining = max(0, secondsRemaining)
    }

    func run(
        readTitle: @escaping () async -> String?,
        onTick: (Int, String?) -> Void,
        onStart: (String?) -> Void
    ) async {
        // Immediate recording gets its title from the runner's background polling.
        let titleTask: Task<Void, Never>? = secondsRemaining > 0
            ? Task { [weak self] in
                let title = await readTitle()
                self?.title = title
                self?.titleRead = true
            }
            : nil
        defer { titleTask?.cancel() }

        let titleDeadline = ContinuousClock.now.advanced(by: Self.titleWaitLimit)
        while titleTask != nil, !titleRead, ContinuousClock.now < titleDeadline {
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                return
            }
        }
        guard !Task.isCancelled else { return }
        while secondsRemaining > 0 {
            onTick(secondsRemaining, title)
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            secondsRemaining -= 1
        }
        guard !Task.isCancelled else { return }
        onStart(title)
    }
}
