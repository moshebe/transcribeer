import AppKit
import Foundation
import TranscribeerSessions

/// The one outline item open in a text field on the session page. The
/// session folder and the outline the edit started from are kept with the
/// text, so a save after the user opened another session, closed the
/// window or quit still goes to the right folder. The texts are saved when
/// the edit ends: Return, a click elsewhere, another edit, another session,
/// the page closing or the app quitting. Esc ends it without a save.
@MainActor
@Observable
final class OutlineEditState {
    /// What is open: an item, or a new item of a kind.
    enum Target: Hashable {
        case item(SessionOutline.ItemID)
        case new(SessionOutline.ItemKind)

        var kind: SessionOutline.ItemKind {
            switch self {
            case let .item(item): item.kind
            case let .new(kind): kind
            }
        }
    }

    /// Saves a change to the outline in a folder; `Date` is the outline's
    /// `created_at` when the edit started.
    typealias Apply = (OutlineOp, URL, Date) -> Void

    private(set) var target: Target?
    private(set) var session: URL?
    var text = ""
    var owner = ""
    var due = ""
    @ObservationIgnored private var base = Date.distantPast
    @ObservationIgnored private var original = SessionOutline.ItemText(text: "")
    @ObservationIgnored private var apply: Apply?
    @ObservationIgnored nonisolated(unsafe) private var quitObserver: NSObjectProtocol?
    @ObservationIgnored private let center: NotificationCenter

    /// `center` tells when the app quits.
    init(center: NotificationCenter = .default) {
        self.center = center
        quitObserver = center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil,
        ) { [weak self] _ in
            // Posted on the main thread before the app ends: save now.
            MainActor.assumeIsolated { self?.commit() }
        }
    }

    deinit {
        if let quitObserver { center.removeObserver(quitObserver) }
    }

    var isEditing: Bool { target != nil }

    func isEditing(_ target: Target, in session: URL) -> Bool {
        self.target == target && self.session?.path == session.path
    }

    /// Open `target` of the outline in `session`. An open edit is saved first.
    /// `current` is the item's text now; `nil` for a new item.
    func begin(
        _ target: Target,
        current: SessionOutline.ItemText?,
        session: URL,
        base: Date,
        apply: @escaping Apply,
    ) {
        commit()
        self.target = target
        self.session = session
        self.base = base
        self.apply = apply
        original = current ?? SessionOutline.ItemText(text: "")
        text = original.text
        owner = original.owner ?? ""
        due = original.due ?? ""
    }

    /// Save the texts, when they changed, and end the edit. An empty text
    /// keeps the item as it was and adds nothing.
    func commit() {
        guard let target, let session, let apply else { return }
        let edited = SessionOutline.ItemText(
            text: text,
            owner: Self.nonBlank(owner),
            due: Self.nonBlank(due),
        )
        let base = base
        reset()
        switch target {
        case let .item(item):
            guard edited != original else { return }
            apply(.update(item, edited), session, base)
        case let .new(kind):
            guard Self.nonBlank(edited.text) != nil else { return }
            apply(.add(kind, edited), session, base)
        }
    }

    /// End the edit without a save.
    func cancel() {
        reset()
    }

    private func reset() {
        target = nil
        session = nil
        apply = nil
        text = ""
        owner = ""
        due = ""
    }

    private static func nonBlank(_ text: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}
