import SwiftUI

/// The processing queue in the History detail area: what runs now, what
/// waits and why, and sessions whose last run failed.
struct QueueView: View {
    /// Sidebar tag of the Queue row. Session tags are folder paths, so it
    /// cannot match a session.
    static let selectionTag = "transcribeer://queue"

    /// "Change" opens the limits on the Pipeline page.
    static let settingsDestination = SettingsDestination.concurrencyLimits

    let runner: PipelineRunner
    let sessions: [Session]
    let config: AppConfig
    let onOpenSettings: () -> Void
    let onTryAgain: (Session) -> Void
    let onDismissFailure: (Session) -> Void

    var body: some View {
        let running = runner.runningJobs
        let waiting = runner.waitingJobs
        let failed = failedSessions
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.top, 20)
                .padding(.bottom, 14)
                .pageColumn()
            if running.isEmpty, waiting.isEmpty, failed.isEmpty {
                PanelMessage(
                    title: "Nothing is running.",
                    detail: "Meetings you record or send to transcription or summary show here.",
                ) {
                    Button("Change Limits…", action: onOpenSettings)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        QueueSection(title: "Running now", emptyText: running.isEmpty ? "Nothing is running." : nil) {
                            ForEach(running) { job in
                                RunningJobRow(job: job, name: name(of: job.session), runner: runner)
                            }
                        }
                        QueueSection(title: "Waiting", emptyText: waiting.isEmpty ? "Nothing is waiting." : nil) {
                            ForEach(Array(waiting.enumerated()), id: \.element.id) { index, job in
                                WaitingJobRow(
                                    job: job,
                                    name: name(of: job.session),
                                    isFirst: index == 0,
                                    runner: runner,
                                )
                            }
                        }
                        if !failed.isEmpty {
                            QueueSection(title: "Needs attention", emptyText: nil) {
                                ForEach(failed) { session in
                                    FailedSessionRow(
                                        session: session,
                                        onTryAgain: { onTryAgain(session) },
                                        onDismiss: { onDismissFailure(session) },
                                    )
                                }
                            }
                        }
                    }
                    .padding(.bottom, PageStyle.gutter)
                    .pageColumn()
                }
            }
        }
    }

    /// Same title and facts line as the top of the session page.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Queue")
                .font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                Text(QueueText.limitsLine(
                    runner.concurrencyLimits,
                    transcription: TranscriptionBackend.from(config.transcriptionBackend),
                    summary: LLMBackend.from(config.llmBackend),
                ))
                Button("Change", action: onOpenSettings)
                    .buttonStyle(.link)
                    .accessibilityLabel("Change how many run at once")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - Sections

/// A titled card of rows, with a line of text when it has no rows.
private struct QueueSection<Rows: View>: View {
    let title: String
    let emptyText: String?
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                if let emptyText {
                    Text(emptyText)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                }
                Group { rows }
                    .padding(.vertical, 10)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageCard()
        }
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

    /// Step of a job without a percentage: the speaker separation stage, or the summary.
    private var stepText: String {
        if job.stage == .speakers || job.stage == .separation {
            return job.transcription.phase ?? "Starting…"
        }
        return job.liveSummary.isEmpty ? "Starting…" : "Writing…"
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
                Text(stepText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name) progress")
            .accessibilityValue(stepText)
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
    }
}

private struct FailedSessionRow: View {
    let session: Session
    let onTryAgain: () -> Void
    let onDismiss: () -> Void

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
            Button("Dismiss", action: onDismiss)
                .accessibilityLabel("Dismiss the failure of \(session.name)")
            Button("Try again", action: onTryAgain)
                .accessibilityLabel("Try \(session.name) again")
        }
    }
}
