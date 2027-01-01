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
    /// (a session the pipeline still writes).
    @discardableResult
    static func run(_ dirs: [URL], rules: TagRules, skip: (URL) -> Bool) async -> Outcome {
        let clock = ContinuousClock()
        var longest = Duration.zero
        var changed: [URL] = []
        var index = dirs.startIndex
        while index < dirs.endIndex {
            let start = clock.now
            while index < dirs.endIndex, clock.now - start < stepBudget {
                let dir = dirs[index]
                index += 1
                if !skip(dir), SessionManager.applyTagRules(dir, rules: rules) {
                    changed.append(dir)
                }
            }
            longest = max(longest, clock.now - start)
            // A short sleep, not a yield: it lets the run loop handle events.
            if index < dirs.endIndex {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        return Outcome(changed: changed, longestStep: longest)
    }
}
