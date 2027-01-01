import Foundation

// MARK: - Edits by the user

/// The changes the user can make to an outline. Each one returns `true`
/// when the outline changed, and then sets `editedAt`. The text goes through
/// the same rules as a file (`Check.text`): one line, trimmed, cut at its
/// limit. An empty text never replaces a text and never adds an item.
public extension SessionOutline {
    /// The kind of an item in the outline.
    enum ItemKind: String, CaseIterable, Sendable {
        case topic
        case actionItem
        case decision

        /// Most items of this kind in one outline.
        public var limit: Int {
            switch self {
            case .topic: Limits.topics
            case .actionItem: Limits.actionItems
            case .decision: Limits.decisions
            }
        }
    }

    /// One item, by its kind and its place in its list.
    struct ItemID: Hashable, Sendable {
        public let kind: ItemKind
        public let index: Int

        public init(_ kind: ItemKind, _ index: Int) {
            self.kind = kind
            self.index = index
        }
    }

    /// The texts of an item. `owner` and `due` are for action items only.
    struct ItemText: Equatable, Sendable {
        public var text: String
        public var owner: String?
        public var due: String?

        public init(text: String, owner: String? = nil, due: String? = nil) {
            self.text = text
            self.owner = owner
            self.due = due
        }
    }

    /// Number of items of `kind`.
    func count(_ kind: ItemKind) -> Int {
        switch kind {
        case .topic: topics.count
        case .actionItem: actionItems.count
        case .decision: decisions.count
        }
    }

    /// True while `kind` is under its limit.
    func canAdd(_ kind: ItemKind) -> Bool {
        count(kind) < kind.limit
    }

    /// The texts of `item`, or `nil` when there is no such item.
    func text(of item: ItemID) -> ItemText? {
        guard item.index >= 0, item.index < count(item.kind) else { return nil }
        switch item.kind {
        case .topic: return ItemText(text: topics[item.index].title)
        case .decision: return ItemText(text: decisions[item.index].text)
        case .actionItem:
            let action = actionItems[item.index]
            return ItemText(text: action.text, owner: action.owner, due: action.due)
        }
    }

    /// Number of action items that are done.
    var doneCount: Int {
        actionItems.count(where: \.done)
    }

    /// Check off an action item, or take the check back.
    @discardableResult
    mutating func setDone(_ done: Bool, actionItem index: Int, at date: Date = Date()) -> Bool {
        guard actionItems.indices.contains(index), actionItems[index].done != done else { return false }
        actionItems[index].done = done
        editedAt = date
        return true
    }

    /// Change the texts of `item`. An empty owner or due removes it; an
    /// empty text changes nothing.
    @discardableResult
    mutating func update(_ item: ItemID, to new: ItemText, at date: Date = Date()) -> Bool {
        guard let old = text(of: item), let cleaned = Self.cleaned(new, kind: item.kind), cleaned != old
        else { return false }
        switch item.kind {
        case .topic: topics[item.index].title = cleaned.text
        case .decision: decisions[item.index].text = cleaned.text
        case .actionItem:
            actionItems[item.index].text = cleaned.text
            actionItems[item.index].owner = cleaned.owner
            actionItems[item.index].due = cleaned.due
        }
        editedAt = date
        return true
    }

    /// Remove `item`.
    @discardableResult
    mutating func delete(_ item: ItemID, at date: Date = Date()) -> Bool {
        guard item.index >= 0, item.index < count(item.kind) else { return false }
        switch item.kind {
        case .topic: topics.remove(at: item.index)
        case .decision: decisions.remove(at: item.index)
        case .actionItem: actionItems.remove(at: item.index)
        }
        editedAt = date
        return true
    }

    /// Add an item with no time at the end of its list. Returns where it
    /// went, or `nil` for an empty text or a full list.
    @discardableResult
    mutating func add(_ kind: ItemKind, _ new: ItemText, at date: Date = Date()) -> ItemID? {
        guard canAdd(kind), let cleaned = Self.cleaned(new, kind: kind) else { return nil }
        switch kind {
        case .topic: topics.append(Topic(title: cleaned.text, startSeconds: nil))
        case .decision: decisions.append(Decision(text: cleaned.text, startSeconds: nil))
        case .actionItem:
            let item = ActionItem(text: cleaned.text, owner: cleaned.owner, due: cleaned.due, startSeconds: nil)
            actionItems.append(item)
        }
        editedAt = date
        return ItemID(kind, count(kind) - 1)
    }

    /// Give every action item owned by `old` (same text, without case) the
    /// owner `new`, for a speaker rename. Not a user edit: `editedAt` stays.
    @discardableResult
    mutating func renameOwner(_ old: String, to new: String) -> Bool {
        guard let name = Check.text(new, max: Limits.nameLength) else { return false }
        var changed = false
        for index in actionItems.indices {
            guard let owner = actionItems[index].owner,
                  owner.caseInsensitiveCompare(old) == .orderedSame, owner != name
            else { continue }
            actionItems[index].owner = name
            changed = true
        }
        return changed
    }

    /// `text` by the rules of a file, or `nil` with no text.
    private static func cleaned(_ new: ItemText, kind: ItemKind) -> ItemText? {
        let max = kind == .topic ? Limits.titleLength : Limits.textLength
        guard let text = Check.text(new.text, max: max) else { return nil }
        guard kind == .actionItem else { return ItemText(text: text) }
        return ItemText(
            text: text,
            owner: new.owner.flatMap { Check.text($0, max: Limits.nameLength) },
            due: new.due.flatMap { Check.text($0, max: Limits.dueLength) },
        )
    }
}
