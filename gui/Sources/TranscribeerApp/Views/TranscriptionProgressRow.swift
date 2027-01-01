import SwiftUI
import WhisperKit

/// Progress strip shown at the bottom of the session detail view while
/// WhisperKit is loading or transcribing. Drives the live ETA using the
/// session-scoped `ETAEstimator` owned by the parent so re-transcribes
/// reuse the same state.
///
/// `etaEstimator` is a reference type passed by identity — mutations to
/// its internal EMA happen inside `estimate(...)` and are observed on the
/// next `TimelineView` tick, so the child never reassigns the reference
/// and doesn't need a `@Binding`.
struct TranscriptionProgressRow: View {
    let runner: PipelineRunner
    /// The session this row shows. Each running job has its own progress.
    let session: URL
    let startedAt: Date?
    let etaEstimator: ETAEstimator

    var body: some View {
        HStack(spacing: 12) {
            Text(progressLabel)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 140, alignment: .leading)
                .help(progressLabel)

            if let mic = run?.micProgress, let sys = run?.sysProgress {
                VStack(alignment: .leading, spacing: 4) {
                    sourceProgressRow(label: "Mic", value: mic)
                    sourceProgressRow(label: "Sys", value: sys)
                }
            } else if let progress = run?.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            } else {
                ProgressView().progressViewStyle(.linear)
            }

            if let startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text(timerLabel(startedAt: startedAt, now: context.date))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 140, alignment: .trailing)
                }
            }

            stopButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var run: TranscriptionRun? { runner.transcriptionRun(for: session) }

    private var isCancelling: Bool { runner.runningJob(for: session)?.isCancelling ?? false }

    /// Single labelled row for a per-source (mic/sys) progress bar.
    private func sourceProgressRow(label: String, value: Double) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
            ProgressView(value: value)
                .progressViewStyle(.linear)
            Text("\(Int(value * 100))%")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .trailing)
        }
    }

    private var stopButton: some View {
        Button {
            ProcessingCancel.cancel(runner, session: session)
        } label: {
            Label("Cancel Transcription", systemImage: "xmark.circle")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(isCancelling)
        .help(isCancelling ? "Cancelling…" : "Cancel transcription")
        .accessibilityLabel(isCancelling ? "Cancelling" : "Cancel transcription")
    }

    /// `01:23` while warming up, `01:23 · ~00:45 left` once ETA is stable.
    private func timerLabel(startedAt: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        let elapsedString = formatMMSS(Int(elapsed))
        guard
            let progress = run?.progress,
            let eta = etaEstimator.estimate(progress: progress, elapsed: elapsed)
        else { return elapsedString }
        return "\(elapsedString) · ~\(formatMMSS(Int(eta.rounded()))) left"
    }

    private func formatMMSS(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    /// Top-level status text shown to the left of the bar. Prefers the
    /// cloud-path `transcriptionPhase` when available ("Transcribing 3 of
    /// 6 chunks · OpenAI"), falling back to the legacy model-state label
    /// for local WhisperKit transcription and idle/loading states.
    private var progressLabel: String {
        if isCancelling { return "Cancelling…" }
        if let phase = run?.phase {
            return phase
        }
        if run?.progress != nil { return "Transcribing…" }
        return switch runner.transcriptionService.modelState {
        case .downloading: "Downloading model…"
        case .downloaded: "Model downloaded"
        case .prewarming: "Preparing model…"
        case .prewarmed: "Model ready"
        case .loading: "Loading model…"
        case .unloading: "Unloading model…"
        case .loaded, .unloaded: "Transcribing…"
        }
    }
}
