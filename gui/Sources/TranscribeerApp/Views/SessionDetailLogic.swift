import Foundation

/// Pure display rules for `SessionDetailView`. They live here so tests can
/// check them without a view.
enum SessionDetailLogic {
    /// The progress row belongs to the session that is being transcribed.
    /// Other sessions do not show it, even while the runner is busy.
    static func showsProgressRow(
        isTranscribingThisSession: Bool,
        hasProgress: Bool,
        isModelBusy: Bool,
    ) -> Bool {
        isTranscribingThisSession && (hasProgress || isModelBusy)
    }
}
