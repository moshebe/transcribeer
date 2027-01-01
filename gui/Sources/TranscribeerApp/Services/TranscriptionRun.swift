import Foundation

/// Progress, live text and detected language of one transcription. Each job
/// owns its own, so two transcriptions at once never mix their values.
@Observable @MainActor
final class TranscriptionRun {
    /// Combined progress (0...1), `nil` before the first value.
    var progress: Double?
    var micProgress: Double?
    var sysProgress: Double?

    /// Per-source snapshots from the cloud tracker, with chunk counts.
    var micSnapshot: CloudProgressTracker.Snapshot?
    var sysSnapshot: CloudProgressTracker.Snapshot?

    /// Display name of the cloud backend ("OpenAI", "Gemini") while it runs.
    var cloudBackendName: String?

    /// Segments found so far. Drives the live transcript preview.
    var liveSegments: [TranscriptSegment] = []

    /// Language the backend detected in `auto` mode. `nil` for an explicit
    /// language or when nothing was detected.
    var detectedLanguage: String?

    /// `true` from the start of mic speaker separation, also while it waits
    /// for its turn (`DiarizationGate`), to the end of the run.
    var isSeparatingSpeakers = false

    /// What the run does now: "Separating speakers…" on any backend, or the
    /// cloud step ("Transcribing 3 of 6 chunks · OpenAI"). `nil` otherwise.
    var phase: String? {
        if isSeparatingSpeakers { return "Separating speakers…" }
        guard let backendName = cloudBackendName else { return nil }
        let snapshots = [micSnapshot, sysSnapshot].compactMap { $0 }
        let total = snapshots.reduce(0) { $0 + $1.total }
        guard total > 0 else { return "Preparing audio…" }
        let completed = snapshots.reduce(0) { $0 + $1.completed }
        if completed == total { return "Finalizing transcript…" }
        let inFlight = snapshots.reduce(0) { $0 + $1.inFlight }
        if completed == 0, inFlight == 0 { return "Uploading to \(backendName)…" }
        return "Transcribing \(completed + 1) of \(total) chunks · \(backendName)"
    }

    /// Start values for a run with the given sources.
    func begin(mic: Bool = true, sys: Bool = true) {
        progress = 0
        micProgress = mic ? 0 : nil
        sysProgress = sys ? 0 : nil
        micSnapshot = nil
        sysSnapshot = nil
        liveSegments = []
        detectedLanguage = nil
        isSeparatingSpeakers = false
    }

    /// Clear the progress values when the run ends. Keeps the segments and
    /// the detected language: the caller commits them next.
    func end() {
        progress = nil
        micProgress = nil
        sysProgress = nil
        micSnapshot = nil
        sysSnapshot = nil
        cloudBackendName = nil
        isSeparatingSpeakers = false
    }

    func applyMicProgress(_ value: Double) {
        guard micProgress != value else { return }
        micProgress = value
        updateCombinedProgress()
    }

    func applySysProgress(_ value: Double) {
        guard sysProgress != value else { return }
        sysProgress = value
        updateCombinedProgress()
    }

    func applyMicSnapshot(_ snapshot: CloudProgressTracker.Snapshot) {
        micSnapshot = snapshot
        applyMicProgress(snapshot.fraction)
    }

    func applySysSnapshot(_ snapshot: CloudProgressTracker.Snapshot) {
        sysSnapshot = snapshot
        applySysProgress(snapshot.fraction)
    }

    private func updateCombinedProgress() {
        progress = switch (micProgress, sysProgress) {
        case (nil, nil): nil
        case let (mic?, nil): mic
        case let (nil, sys?): sys
        case let (mic?, sys?): (mic + sys) / 2
        }
    }
}
