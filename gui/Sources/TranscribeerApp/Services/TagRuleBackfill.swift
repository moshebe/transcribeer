import Foundation
import TranscribeerSessions

/// Writes the tag rules into `meta.json` of the sessions a full read found.
///
/// The writes run on the main thread, where every other `meta.json` edit is
/// made, so no edit is lost. At the first start with a long history the rules
/// can match thousands of old meetings (1,000 took 4 s in one go, 3,000 took
/// 16 s), so the work runs in short steps (`stepBudget`) and the window
/// stays responsive between them. The rows are not read again in the steps
/// (about 1.4 ms a row on the main thread): the caller reads the list again,
/// off the main thread, when the run ends.
@MainActor
enum TagRuleBackfill {
    /// Longest time one step may keep the main thread.
    static let stepBudget = Duration.milliseconds(30)

    struct Outcome {
        /// Folders whose `meta.json` changed.
        let changed: [URL]
        /// The longest step on the main thread.
        let longestStep: Duration
    }

    /// Apply `rules` to `dirs`, skipping a folder while `skip` returns true
    /// (a session the pipeline still writes). `clock` measures the steps; a
    /// test passes its own, so the result does not depend on the machine.
    @discardableResult
    static func run<C: Clock>(
        _ dirs: [URL],
        rules: TagRules,
        skip: (URL) -> Bool,
        clock: C = ContinuousClock(),
    ) async -> Outcome where C.Duration == Duration {
        var longest = Duration.zero
        var changed: [URL] = []
        var index = dirs.startIndex
        while index < dirs.endIndex {
            let start = clock.now
            while index < dirs.endIndex, start.duration(to: clock.now) < stepBudget {
                let dir = dirs[index]
                index += 1
                if !skip(dir), SessionManager.applyTagRules(dir, rules: rules) {
                    changed.append(dir)
                }
            }
            longest = max(longest, start.duration(to: clock.now))
            // A short sleep, not a yield: it lets the run loop handle events.
            if index < dirs.endIndex {
                try? await clock.sleep(for: .milliseconds(5))
            }
        }
        return Outcome(changed: changed, longestStep: longest)
    }
}
