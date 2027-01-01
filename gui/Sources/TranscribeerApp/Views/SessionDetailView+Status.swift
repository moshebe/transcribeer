import AppKit
import SwiftUI
import TranscribeerCore
import TranscribeerSessions

// MARK: - SessionDetailView: status + progress

extension SessionDetailView {
    /// The last failed run, until dismissed or a later run succeeds. An empty
    /// tab shows its own failure in full, so the banner does not repeat it.
    @ViewBuilder
    var failureBanner: some View {
        if let failure = detail.lastFailure, failure.stage != emptyTabStage {
            SessionFailureBanner(failure: failure, onDismiss: onDismissFailure)
        }
    }

    /// The stage whose missing result the open tab explains.
    var emptyTabStage: PipelineStage? {
        switch activeTab {
        case .summary: summaryText.isEmpty ? .summarization : nil
        case .transcript: transcriptLines.isEmpty ? .transcription : nil
        case .notes: nil
        }
    }

    func message(for stage: PipelineStage) -> SessionDetailLogic.Message {
        SessionDetailLogic.message(.init(
            stage: stage,
            work: runner.work(on: stage, for: session.path),
            failure: detail.lastFailure?.stage == stage ? detail.lastFailure?.message : nil,
            canRun: stage == .summarization ? detail.canSummarize : detail.canTranscribe,
            canTranscribe: detail.canTranscribe,
        ))
    }

    var summaryMessage: some View {
        let message = message(for: .summarization)
        return PanelMessage(title: message.title, detail: message.detail, isFailure: message.isFailure) {
            messageButtons(message, run: triggerSummarize)
            if message.action == .run {
                Button("Options…") { summaryOptionsOpen.toggle() }
            }
        }
    }

    var transcriptMessage: some View {
        let message = message(for: .transcription)
        return PanelMessage(title: message.title, detail: message.detail, isFailure: message.isFailure) {
            messageButtons(message, run: transcribeWithSettings)
        }
    }

    @ViewBuilder
    func messageButtons(_ message: SessionDetailLogic.Message, run: @escaping () -> Void) -> some View {
        if message.isFailure { Button("Dismiss", action: onDismissFailure) }
        switch message.action {
        case .run: Button(message.buttonTitle, action: run).buttonStyle(.borderedProminent)
        case .transcribe: Button(message.buttonTitle, action: transcribeWithSettings).buttonStyle(.borderedProminent)
        case .removeFromQueue: Button(message.buttonTitle) { runner.removeFromQueue(session.path) }
        case .wait: ProgressView().controlSize(.small)
        case .none: EmptyView()
        }
    }

    func transcribeWithSettings() {
        onTranscribe(.init(language: selectedLanguage.whisperCode, backend: nil))
    }

    func restoreButton(_ stage: PipelineStage, busy: Bool) -> some View {
        RestorePreviousButton(
            stage: stage,
            isVisible: detail.restorableStages.contains(stage) && !busy,
            onRestore: onRestore,
        )
    }

    var showProgressRow: Bool {
        SessionDetailLogic.showsProgressRow(
            isTranscribingThisSession: isTranscribingThisSession,
            hasProgress: runner.transcriptionRun(for: session.path)?.progress != nil,
            isModelBusy: runner.transcriptionService.modelState.isBusy,
        )
    }
}

// MARK: - SessionDetailView: speakers

extension SessionDetailView {
    var fixSpeakersUnavailable: String? {
        SpeakerFixText.unavailable(runner: runner, session: session.path, detail: detail)
    }

    func renameSpeaker(_ label: String, _ name: String?) {
        let folder = session.path
        let store = SpeakerNamesUndo.Store(
            undoManager: undoManager,
            transcript: { SpeakerNamesUndo.transcriptID(in: folder) },
            save: onSetSpeakerNames,
        )
        SpeakerNamesUndo.rename(label, to: name, in: detail.speakerNames, store: store)
    }
}

// MARK: - SessionDetailView: edits that wait for a pause in typing

extension SessionDetailView {
    func scheduleRename(_ newName: String) {
        // Ignore model-driven updates (detail.name sync) — only save user edits.
        guard newName != detail.name else {
            // Typed and taken back: nothing to save.
            nameEdit.cancel()
            return
        }
        nameEdit.schedule(after: .milliseconds(400)) { onRename(newName) }
    }

    /// Save a title and notes that still wait for a pause in typing.
    func saveEdits() {
        nameEdit.flush()
        notesEdit.flush()
    }
}
