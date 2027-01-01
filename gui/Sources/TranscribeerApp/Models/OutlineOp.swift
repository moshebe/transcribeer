import Foundation
import TranscribeerSessions

/// One change the user makes to an outline on the session page.
enum OutlineOp: Equatable {
    case setDone(actionItem: Int, done: Bool)
    case update(SessionOutline.ItemID, SessionOutline.ItemText)
    case delete(SessionOutline.ItemID)
    case add(SessionOutline.ItemKind, SessionOutline.ItemText)

    /// Apply the change; `true` when the outline changed.
    func apply(to outline: inout SessionOutline, at date: Date) -> Bool {
        switch self {
        case let .setDone(index, done): outline.setDone(done, actionItem: index, at: date)
        case let .update(item, text): outline.update(item, to: text, at: date)
        case let .delete(item): outline.delete(item, at: date)
        case let .add(kind, text): outline.add(kind, text, at: date) != nil
        }
    }

    /// The name of the change in Edit → Undo.
    var actionName: String {
        switch self {
        case .setDone(_, true): "Check Off"
        case .setDone(_, false): "Uncheck"
        case .update: "Edit Outline"
        case let .delete(item): "Delete \(item.kind.title)"
        case let .add(kind, _): "Add \(kind.title)"
        }
    }
}

extension SessionOutline.ItemKind {
    /// "Action Item", for menus and Undo.
    var title: String {
        switch self {
        case .topic: "Topic"
        case .actionItem: "Action Item"
        case .decision: "Decision"
        }
    }

    /// "action item", inside a sentence.
    var name: String {
        switch self {
        case .topic: "topic"
        case .actionItem: "action item"
        case .decision: "decision"
        }
    }
}
