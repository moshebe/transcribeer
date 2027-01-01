import AppKit
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "prompt-editor")

/// State of the Prompts page: the profile list, the selected profile and its
/// text, and the save of that text.
///
/// Typing saves after a short pause. A profile switch, `flush()` (the page
/// disappears or the window closes) and app quit save at once, so a fast
/// switch or a quit never drops the last words.
@MainActor
@Observable
final class PromptProfileEditor {
    enum SaveState: Equatable {
        case saved
        case pending
        case failed(String)
    }

    let directory: URL
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private let usesTrash: Bool

    private(set) var profiles: [String] = []
    private(set) var selection = PromptProfileManager.defaultName
    private(set) var text = ""
    /// Goes up each time `text` is read from disk, so the text view starts a
    /// new undo history and Undo never brings back another profile's text.
    private(set) var loadCount = 0
    private(set) var hasDefaultOverride = false
    private(set) var saveState = SaveState.saved
    var errorMessage: String?

    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var terminationToken: NotificationToken?

    init(
        directory: URL = PromptProfileManager.promptsDir,
        saveDelay: Duration = .milliseconds(500),
        usesTrash: Bool = true,
    ) {
        self.directory = directory
        self.saveDelay = saveDelay
        self.usesTrash = usesTrash
        // Posted on the main thread; a nil queue runs the block before the
        // app exits, which a main-queue block would not.
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil,
        ) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.flush() }
        }
        terminationToken = NotificationToken(observer)
    }

    // MARK: - Derived state

    var isDefaultSelected: Bool { selection == PromptProfileManager.defaultName }

    /// `default` without the user's own text: the prompt that ships with the app.
    var showsBuiltInDefault: Bool { isDefaultSelected && !hasDefaultOverride && saveState == .saved }

    var canReset: Bool { isDefaultSelected && (hasDefaultOverride || text != SummarizationService.defaultPrompt) }

    /// Names a new or renamed profile cannot use.
    func takenNames(excludingSelection: Bool) -> [String] {
        excludingSelection ? profiles.filter { $0 != selection } : profiles
    }

    // MARK: - Loading

    /// Read the list again and select `name`, or keep the selection when it
    /// still exists.
    func reload(select name: String? = nil) {
        guard flush() else { return }
        profiles = PromptProfileManager.listProfiles(in: directory)
        hasDefaultOverride = PromptProfileManager.hasDefaultOverride(in: directory)
        if let name, profiles.contains(name) {
            selection = name
        } else if !profiles.contains(selection) {
            selection = PromptProfileManager.defaultName
        }
        load(selection)
    }

    func select(_ name: String) {
        guard name != selection, profiles.contains(name), flush() else { return }
        selection = name
        load(name)
    }

    private func load(_ name: String) {
        if let onDisk = PromptProfileManager.readContent(name: name, in: directory) {
            text = onDisk
        } else if name == PromptProfileManager.defaultName {
            text = SummarizationService.defaultPrompt
        } else {
            text = ""
        }
        savedText = text
        saveState = .saved
        loadCount += 1
    }

    // MARK: - Editing and saving

    func edit(_ newText: String) {
        guard newText != text else { return }
        text = newText
        saveState = newText == savedText ? .saved : .pending
        scheduleSave()
    }

    /// Save a pending change now. `false` when the save failed: the text is
    /// then only in the editor, so the caller must not replace it.
    @discardableResult
    func flush() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        writeIfChanged()
        return text == savedText
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.writeIfChanged()
        }
    }

    private func writeIfChanged() {
        guard text != savedText else {
            if saveState == .pending { saveState = .saved }
            return
        }
        do {
            try PromptProfileManager.save(name: selection, content: text, in: directory)
            savedText = text
            saveState = .saved
            if isDefaultSelected { hasDefaultOverride = true }
        } catch {
            logger.error("prompt save failed: \(error.localizedDescription, privacy: .private)")
            saveState = .failed(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Profiles

    func create(name: String, content: String) throws {
        flush()
        try PromptProfileManager.save(name: name, content: content, in: directory)
        reload(select: name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Copy the selected profile under a free name and select the copy.
    @discardableResult
    func duplicate() throws -> String {
        flush()
        let name = PromptProfileManager.copyName(for: selection, existing: profiles)
        try PromptProfileManager.save(name: name, content: text, in: directory)
        reload(select: name)
        return name
    }

    func rename(to newName: String) throws {
        flush()
        let target = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        try PromptProfileManager.rename(from: selection, to: target, in: directory)
        reload(select: target)
    }

    /// Delete the selected profile, or for `default` go back to the built-in
    /// prompt. The file goes to the Trash, so the user can get it back.
    func deleteOrReset() throws {
        saveTask?.cancel()
        saveTask = nil
        let name = selection
        let url = PromptProfileManager.fileURL(for: name, in: directory)
        if FileManager.default.fileExists(atPath: url.path) {
            if usesTrash {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                NotificationCenter.default.post(name: PromptProfileManager.didChangeNotification, object: nil)
            } else {
                try PromptProfileManager.delete(name: name, in: directory)
            }
        }
        // Nothing to save: the text on disk is gone on purpose.
        savedText = text
        if name != PromptProfileManager.defaultName { selection = PromptProfileManager.defaultName }
        reload()
    }
}

/// Removes a block observer when its owner goes away.
final class NotificationToken {
    private let observer: NSObjectProtocol

    init(_ observer: NSObjectProtocol) {
        self.observer = observer
    }

    deinit {
        NotificationCenter.default.removeObserver(observer)
    }
}
