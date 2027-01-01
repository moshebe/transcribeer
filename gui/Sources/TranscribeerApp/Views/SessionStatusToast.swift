import SwiftUI

// MARK: - StatusToastPolicy

/// Rules for the History window's status toast.
enum StatusToastPolicy {
    /// The page, the sidebar row and the queue show this as well.
    static let queued = "Queued…"

    /// A meeting name does not count: "Error review: Summary done." is no error.
    static func isError(_ text: String) -> Bool {
        let lower = text
            .replacingOccurrences(of: "\u{2068}[^\u{2069}]*\u{2069}", with: "", options: .regularExpression)
            .lowercased()
        return lower.contains("failed") || lower.contains("error")
    }

    /// A step that waits or runs: a check mark would say that it is done.
    static func isRunning(_ text: String) -> Bool { text.hasSuffix("…") }

    static func symbol(for text: String) -> String {
        if isError(text) { return "exclamationmark.triangle.fill" }
        return isRunning(text) ? "clock" : "checkmark.circle.fill"
    }

    /// `text` with the name of the meeting it is about, for a job that ended
    /// while another page is open: several meetings process at the same time.
    /// The isolates keep a Hebrew name from moving the words next to it.
    static func naming(_ name: String, _ text: String) -> String {
        "\u{2068}\(name)\u{2069}: \(text)"
    }

    /// The result of a run. A run the user stopped or took out of the queue
    /// did not fail, so it does not say so.
    static func text(for result: PipelineRunner.CLIResult, stage: PipelineStage) -> String {
        let isSummary = stage == .summarization
        if result.ok { return isSummary ? "Summary done." : "Transcription done." }
        if result.error == PipelineRunner.cancelledError {
            return isSummary ? "Summary stopped." : "Transcription stopped."
        }
        return "\(isSummary ? "Summarization" : "Transcription") failed: \(result.error)"
    }

    /// How long the toast stays. `nil` keeps it: an empty text has nothing to
    /// clear, and a text that ends in "…" is a running step a later text replaces.
    /// A step shown elsewhere clears too, so it does not stay on another page.
    static func clearDelay(for text: String) -> Duration? {
        if text == queued { return .seconds(3) }
        guard !text.isEmpty, !text.hasSuffix("…") else { return nil }
        return .seconds(isError(text) ? 6 : 3)
    }
}

// MARK: - SessionStatusToast

/// Floating pill at the bottom of the History window's detail column for
/// transient status messages (export success, delete, errors). It lives in
/// `HistoryView`, not in the session detail, so it also shows when no session
/// is selected (for example, after the selected session moves to the Trash).
/// It clears itself after `StatusToastPolicy.clearDelay(for:)`.
struct SessionStatusToast: View {
    @Binding var statusText: String

    var body: some View {
        ZStack {
            if !statusText.isEmpty { pill }
        }
        .task(id: statusText) { await clearLater() }
    }

    private var pill: some View {
        let isError = StatusToastPolicy.isError(statusText)
        let isRunning = StatusToastPolicy.isRunning(statusText)
        return HStack(spacing: 8) {
            Image(systemName: StatusToastPolicy.symbol(for: statusText))
                .foregroundStyle(isError ? Color.red : isRunning ? .secondary : .green)
                .accessibilityHidden(true)
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(.separator.opacity(0.3), lineWidth: 1),
        )
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        // Clear of the player bar.
        .padding(.bottom, 72)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func clearLater() async {
        let shown = statusText
        guard let delay = StatusToastPolicy.clearDelay(for: shown) else { return }
        do { try await Task.sleep(for: delay) } catch { return }
        guard statusText == shown else { return }
        withAnimation(.easeInOut(duration: 0.2)) { statusText = "" }
    }
}
