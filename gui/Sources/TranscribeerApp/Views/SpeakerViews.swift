import CryptoKit
import SwiftUI
import TranscribeerSessions

// MARK: - Undo

/// Undo and Redo for speaker names. The closure saves to the session it
/// was made for, so an undo after switching sessions still goes to the
/// right one.
@MainActor
enum SpeakerNamesUndo {
    private final class Target {}
    private static let target = Target()

    /// Where a change is saved, and which transcript the names belong to.
    struct Store {
        let undoManager: UndoManager?
        /// Changes when the transcript changes (`transcriptID`).
        let transcript: () -> String?
        let save: (SpeakerNames) -> Void
    }

    /// Give `label` a name (`nil` removes it) and register its undo.
    static func rename(_ label: String, to name: String?, in current: SpeakerNames, store: Store) {
        var names = current
        names.set(name, for: label)
        guard names != current else { return }
        store.save(names)
        register(names: names, previous: current, store: store)
    }

    /// Undo puts `previous` back, and Redo `names` again. Only while the
    /// transcript is the same: a new one can give "Speaker 0" to another
    /// person, and the old name would then be on the wrong voice.
    static func register(names: SpeakerNames, previous: SpeakerNames, store: Store) {
        guard let undoManager = store.undoManager, let id = store.transcript() else { return }
        undoManager.registerUndo(withTarget: target) { _ in
            MainActor.assumeIsolated {
                guard store.transcript() == id else { return }
                store.save(previous)
                register(names: previous, previous: names, store: store)
            }
        }
        undoManager.setActionName("Speaker Name")
    }

    /// Identifies the transcript of `session` by its content.
    static func transcriptID(in session: URL) -> String? {
        let url = session.appendingPathComponent(SessionFiles.transcriptFile)
        return (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).description }
    }
}

// MARK: - Fix Speakers status

/// In the Transcript tab bar while "Fix Speakers" waits or runs: what it
/// does now and a Stop button.
struct FixSpeakersStatus: View {
    let runner: PipelineRunner
    let session: URL

    var body: some View {
        if let text {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button("Stop") { stop() }
                    .controlSize(.small)
                    .help(stopHelp)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var job: ProcessingJob? {
        runner.jobs.first { job in
            [.speakers, .separation].contains(job.stage) && PipelineRunner.samePath(job.session, session)
        }
    }

    private var isSeparation: Bool { job?.stage == .separation }

    private var text: String? {
        guard let job else { return nil }
        guard job.isStarted else {
            return isSeparation ? "Speaker separation waits in the queue…" : "Fix Speakers waits in the queue…"
        }
        if let stage = job.transcription.speakerStage { return TranscriptionRun.text(for: stage) }
        return isSeparation ? TranscriptionRun.text(for: .running) : "Fixing speakers…"
    }

    private var stopHelp: String {
        guard isSeparation else { return "Stop fixing the speakers. The transcript stays as it is." }
        return job?.plansSummary == true
            ? "Stop separating the speakers. The transcript stays as it is, and no summary is written."
            : "Stop separating the speakers. The transcript stays as it is."
    }

    private func stop() {
        guard let job else { return }
        runner.cancel(job)
    }
}

// MARK: - Summary offer

/// After "Fix Speakers": the summary was written with the old speakers.
/// Offers "Summarize Again…", which opens the options; it never starts a
/// summary by itself.
struct SummaryOutdatedBanner: View {
    let runner: PipelineRunner
    let session: URL
    let hasSummary: Bool
    /// Opens the summary options. Never starts a summary.
    let onSummarizeAgain: () -> Void

    var body: some View {
        if hasSummary, runner.isSummaryOutdated(session), !runner.isSummarizing(session) {
            banner
        }
    }

    private var banner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "person.2.wave.2")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Speakers fixed")
                    .font(.system(size: 12, weight: .semibold))
                Text("The summary was written with the old speaker labels.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Summarize Again…") {
                runner.dismissSummaryOutdated(session)
                onSummarizeAgain()
            }
            .controlSize(.small)
            Button("Dismiss") { runner.dismissSummaryOutdated(session) }
                .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
        .accessibilityElement(children: .contain)
    }
}
