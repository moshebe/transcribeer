import SwiftUI

/// "Summarize Again" on a summary that the user edited. The new summary
/// does not replace the edit silently: the app asks first, and says that the
/// edit becomes the previous version, which Restore Previous brings back.
enum EditedSummaryPolicy {
    static let title = "Replace your edited summary?"
    static let confirmTitle = "Summarize Again"

    /// True when `session` has a summary that the user edited.
    static func needsConfirmation(_ session: URL) -> Bool {
        let summary = session.appendingPathComponent(PipelineStage.summarization.resultFile)
        guard FileManager.default.fileExists(atPath: summary.path) else { return false }
        return SessionManager.summaryEditedAt(in: SessionManager.readMeta(session)) != nil
    }

    static func message(hasPrevious: Bool) -> String {
        let keep = "You edited this summary. The new summary takes its place, and your edited text becomes "
            + "the previous version. To get it back, click Restore Previous."
        return hasPrevious ? keep + " The version that Restore Previous keeps now is removed." : keep
    }
}

/// A summary request that waits for the user to confirm.
struct PendingSummaryRequest: Identifiable {
    let session: Session
    let request: SessionDetailView.SummaryRequest

    var id: String { session.id }
}

extension View {
    /// Asks before a new summary replaces an edited one.
    func editedSummaryConfirmation(
        _ pending: Binding<PendingSummaryRequest?>,
        onConfirm: @escaping (Session, SessionDetailView.SummaryRequest) -> Void,
    ) -> some View {
        confirmationDialog(
            EditedSummaryPolicy.title,
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: pending.wrappedValue,
        ) { request in
            Button(EditedSummaryPolicy.confirmTitle) { onConfirm(request.session, request.request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(EditedSummaryPolicy.message(
                hasPrevious: SessionManager.hasPrevious(.summarization, in: request.session.path),
            ))
        }
    }
}

/// Decides whether a summary run may start now. A session whose summary is
/// open in the editor waits until the edit ends; a run that replaces an
/// edited summary waits for the user to confirm.
@MainActor
@Observable
final class SummaryEditGate {
    static let finishEditFirst = "Finish editing the summary first."
    static let replacedEdit = "New summary ready. Restore Previous brings back your edited summary."

    /// The session folder whose summary is open in the editor.
    var editingSession: URL?
    var pending: PendingSummaryRequest?

    /// `nil` when the run can start; otherwise the status text to show.
    func block(_ session: Session, _ request: SessionDetailView.SummaryRequest, replacesEdit: Bool) -> String? {
        if editingSession?.path == session.id { return Self.finishEditFirst }
        guard !replacesEdit, EditedSummaryPolicy.needsConfirmation(session.path) else { return nil }
        pending = PendingSummaryRequest(session: session, request: request)
        return ""
    }

    static func statusText(for result: PipelineRunner.CLIResult, replacesEdit: Bool) -> String {
        result.ok && replacesEdit ? replacedEdit : StatusToastPolicy.text(for: result, stage: .summarization)
    }

    /// Saves through the runner, which refuses while a summary is written
    /// and when another summary is on disk.
    static func save(with runner: PipelineRunner) -> SummaryEditState.Save {
        { folder, text, base in runner.saveEditedSummary(text, session: folder, basedOn: base) }
    }

    /// Puts the edited text back over a summary that replaced it.
    static func putBack(with runner: PipelineRunner) -> SummaryEditState.PutBack {
        { folder, text in runner.useEditedSummary(text, session: folder) }
    }
}
