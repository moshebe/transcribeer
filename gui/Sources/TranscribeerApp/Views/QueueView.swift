import SwiftUI

/// The processing queue in the History detail area: what runs now, what
/// waits and why, and sessions whose last run failed.
struct QueueView: View {
    /// Sidebar tag of the Queue row. Session tags are folder paths, so it
    /// cannot match a session.
    static let selectionTag = "transcribeer://queue"

    let runner: PipelineRunner
    let sessions: [Session]
    let onOpenSettings: () -> Void
    let onTryAgain: (Session) -> Void

    var body: some View {
        let running = runner.runningJobs
        let waiting = runner.waitingJobs
        let failed = failedSessions
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if running.isEmpty, waiting.isEmpty, failed.isEmpty {
                ContentUnavailableView("Nothing is running.", systemImage: "tray")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    Section("Running now") {
                        if running.isEmpty { emptyLine("Nothing is running.") }
                        ForEach(running) { job in
                            RunningJobRow(job: job, name: name(of: job.session), runner: runner)
                        }
                    }
                    Section("Waiting") {
                        if waiting.isEmpty { emptyLine("Nothing is waiting.") }
                        ForEach(Array(waiting.enumerated()), id: \.element.id) { index, job in
                            WaitingJobRow(job: job, name: name(of: job.session), isFirst: index == 0, runner: runner)
                        }
                    }
                    if !failed.isEmpty {
                        Section("Needs attention") {
                            ForEach(failed) { session in
                                FailedSessionRow(session: session) { onTryAgain(session) }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Queue")
                .font(.title2.weight(.semibold))
            Text(QueueText.limitsLine(runner.concurrencyLimits))
                .foregroundStyle(.secondary)
            Button("Change", action: onOpenSettings)
                .buttonStyle(.link)
                .accessibilityLabel("Change how many run at once")
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary)
    }

    /// Sessions whose last run failed and that no job uses now.
    private var failedSessions: [Session] {
        sessions.filter { $0.lastFailure != nil && !runner.isSessionInUse($0.path) }
    }

    private func name(of session: URL) -> String {
        sessions.first { PipelineRunner.samePath($0.path, session) }?.name
            ?? SessionManager.displayName(session)
    }
}

// MARK: - Sidebar row

/// "Queue" row at the top of the History sidebar, with the number of jobs.
struct QueueSidebarRow: View {
    let jobCount: Int

    var body: some View {
        Label {
            HStack {
                Text("Queue")
                Spacer()
                if jobCount != 0 {
                    Text("\(jobCount)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: "list.bullet.rectangle")
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(jobCount == 1 ? "Queue, 1 job" : "Queue, \(jobCount) jobs")
    }
}

// MARK: - Rows

/// A session name in the direction of its own text (Hebrew names right to left).
private struct SessionNameText: View {
    let name: String

    var body: some View {
        let direction = TextDirection.paragraphDirection(name)
        Text(name)
            .fontWeight(.medium)
            .lineLimit(1)
            .truncationMode(.tail)
            .environment(\.layoutDirection, direction)
            .frame(maxWidth: .infinity, alignment: direction == .rightToLeft ? .trailing : .leading)
    }
}

private struct RunningJobRow: View {
    let job: ProcessingJob
    let name: String
    let runner: PipelineRunner

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                SessionNameText(name: name)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                progress
            }
            Button(job.isCancelling ? "Stopping…" : "Stop") {
                ProcessingCancel.cancel(job, runner: runner)
            }
            .disabled(job.isCancelling)
            .accessibilityLabel("Stop \(name)")
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        guard job.phase == .running else {
            return QueueText.waiting(stage: job.stage, lane: job.lane, reason: job.blockReason)
        }
        return QueueText.running(
            stage: job.stage,
            transcription: job.transcriptionBackend,
            summary: job.summaryBackend,
        )
    }

    @ViewBuilder
    private var progress: some View {
        if job.stage == .transcription, let value = job.transcription.progress {
            HStack(spacing: 8) {
                ProgressView(value: value)
                Text("\(Int(value * 100))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name) progress")
            .accessibilityValue("\(Int(value * 100)) percent")
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.linear)
                Text(job.liveSummary.isEmpty ? "Starting…" : "Writing…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name) progress")
            .accessibilityValue(job.liveSummary.isEmpty ? "Starting" : "Writing")
        }
    }
}

private struct WaitingJobRow: View {
    let job: ProcessingJob
    let name: String
    let isFirst: Bool
    let runner: PipelineRunner

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                SessionNameText(name: name)
                Text(QueueText.waiting(stage: job.stage, lane: job.lane, reason: job.blockReason))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !isFirst {
                Button("Run next") { runner.runNext(job) }
                    .accessibilityLabel("Run \(name) next")
            }
            Button("Remove") { runner.remove(job) }
                .accessibilityLabel("Remove \(name) from the queue")
        }
        .padding(.vertical, 2)
    }
}

private struct FailedSessionRow: View {
    let session: Session
    let onTryAgain: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                SessionNameText(name: session.name)
                if let failure = session.lastFailure {
                    Text(QueueText.failure(failure))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Button("Try again", action: onTryAgain)
                .accessibilityLabel("Try \(session.name) again")
        }
        .padding(.vertical, 2)
    }
}
