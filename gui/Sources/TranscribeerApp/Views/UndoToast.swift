import SwiftUI

/// Floating pill with a message and an Undo button, at the bottom of the
/// History detail column. It hides itself after `duration`.
struct UndoToast: View {
    let message: String
    var duration: Duration = .seconds(8)
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            DirectionalText(message)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Undo", action: onUndo)
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .semibold))
                .help("Put it back. Edit > Undo does the same.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator.opacity(0.3), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isStaticText)
        .padding(.bottom, 72)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: message) {
            do { try await Task.sleep(for: duration) } catch { return }
            onDismiss()
        }
        .onAppear {
            AccessibilityNotification.Announcement(message).post()
        }
    }
}

/// The toasts at the bottom of the History window: Undo after a delete, and
/// the status of the last action.
struct HistoryToasts: View {
    let trashUndo: SessionTrashUndo
    @Binding var statusText: String
    let onRestore: ([TrashedSession]) -> Void
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 8) {
            if !trashUndo.lastTrashed.isEmpty {
                UndoToast(message: SessionTrash.movedMessage(trashUndo.lastTrashed)) {
                    onRestore(trashUndo.takeForUndo(undoManager: undoManager))
                } onDismiss: {
                    withAnimation { trashUndo.dismiss() }
                }
            }
            SessionStatusToast(statusText: $statusText)
        }
    }
}
