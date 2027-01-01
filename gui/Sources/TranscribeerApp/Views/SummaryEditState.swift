import AppKit
import Foundation
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "summary-edit")

/// The state of one edit of a session's summary: the text, the automatic
/// save, and its result. The session folder is kept with the text, so a save
/// that ends after the user opens another session still goes to the right
/// folder. The summary the edit started from (`base`) is kept too: when
/// another summary is on disk, no save lands on it, and the user decides
/// what to do with the text (`summaryReplaced`).
@MainActor
@Observable
final class SummaryEditState {
    enum FinishOutcome: Equatable {
        case notEditing
        /// The edit ended; `changed` tells whether the file changed.
        case closed(changed: Bool)
        /// The last save failed: the edit stays open, so the text is not lost.
        case saveFailed
    }

    enum SaveStatus: Equatable {
        case unchanged
        case saving
        case saved
        case failed(String)
    }

    /// Writes the text to the session folder, when the summary on disk is
    /// still the one the edit started from; returns why not, or `nil`.
    typealias Save = (URL, String, SessionManager.SummaryBase) -> SummarySaveFailure?
    /// Writes the text as a new version over the summary on disk.
    typealias PutBack = (URL, String) -> SummarySaveFailure?

    private(set) var session: URL?
    var text = ""
    private(set) var status = SaveStatus.unchanged
    /// The summary the edit started from.
    private(set) var base = SessionManager.SummaryBase(completedAt: nil)
    /// Another summary was saved while the user edited: the text is not
    /// saved, and no save is tried again until the user decides.
    private(set) var summaryReplaced = false
    /// Where the caret starts, as a UTF-16 offset in `text`.
    private(set) var initialCaret: Int?
    let controller = SummaryEditorController()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var didSave = false
    /// Wait after the last key before a save.
    @ObservationIgnored var delay = Duration.milliseconds(700)
    /// The save of the last change, kept for a save when the app quits.
    @ObservationIgnored private var lastSave: Save?
    @ObservationIgnored nonisolated(unsafe) private var quitObserver: NSObjectProtocol?
    @ObservationIgnored private let center: NotificationCenter

    /// `center` is the notification center that tells when the app quits.
    init(center: NotificationCenter = .default) {
        self.center = center
        quitObserver = center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil,
        ) { [weak self] _ in
            // AppKit posts it on the main thread, before the app ends: the
            // save must run now, not after the save delay.
            MainActor.assumeIsolated { self?.saveBeforeQuit() }
        }
    }

    deinit {
        if let quitObserver { center.removeObserver(quitObserver) }
    }

    var isEditing: Bool { session != nil }
    var hasUnsavedText: Bool { isEditing && text != savedText }

    func start(session: URL, text: String, caret: Int?, base: SessionManager.SummaryBase) {
        self.session = session
        self.text = text
        self.base = base
        savedText = text
        initialCaret = caret
        status = .unchanged
        summaryReplaced = false
        didSave = false
    }

    /// Saves after a short pause in typing.
    func textDidChange(save: @escaping Save) {
        lastSave = save
        guard hasUnsavedText else { return }
        saveTask?.cancel()
        status = .saving
        saveTask = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush(save: save)
        }
    }

    /// Saves now when there is unsaved text. Returns `false` when the save
    /// failed.
    @discardableResult
    func flush(save: Save) -> Bool {
        saveTask?.cancel()
        saveTask = nil
        guard let session, hasUnsavedText else { return true }
        guard !summaryReplaced else {
            status = .failed(SummarySaveFailure.replaced.message)
            return false
        }
        let snapshot = text
        if let failure = save(session, snapshot, base) {
            logger.error("summary save failed, \(failure.message.count, privacy: .public) characters of error text")
            status = .failed(failure.message)
            summaryReplaced = failure == .replaced
            return false
        }
        savedText = snapshot
        status = .saved
        didSave = true
        return true
    }

    /// Quit within the save delay: save now, so the last words are kept.
    func saveBeforeQuit() {
        saveNow()
    }

    /// Save unsaved text now, with the save of the last change. A summary
    /// job calls it before it starts (`PipelineRunner.saveOpenSummaryEdit`).
    func saveNow() {
        guard let lastSave else { return }
        flush(save: lastSave)
    }

    /// After `summaryReplaced`: the text becomes the summary, as the user
    /// chose, and the replaced one the previous version. The edit goes on.
    @discardableResult
    func useText(putBack: PutBack) -> Bool {
        guard let session, summaryReplaced else { return false }
        saveTask?.cancel()
        saveTask = nil
        let snapshot = text
        if let failure = putBack(session, snapshot) {
            status = .failed(failure.message)
            return false
        }
        // The text has no `summarization_meta` (`commitEditedSummary`).
        base = SessionManager.SummaryBase(completedAt: nil)
        summaryReplaced = false
        savedText = snapshot
        status = .saved
        didSave = true
        return true
    }

    /// Ends the edit without a save: the user keeps the summary on disk.
    @discardableResult
    func discard() -> FinishOutcome {
        guard isEditing else { return .notEditing }
        saveTask?.cancel()
        saveTask = nil
        let changed = didSave
        reset()
        return .closed(changed: changed)
    }

    /// Saves, then ends the edit.
    @discardableResult
    func finish(save: Save) -> FinishOutcome {
        guard isEditing else { return .notEditing }
        guard flush(save: save) else { return .saveFailed }
        let changed = didSave
        reset()
        return .closed(changed: changed)
    }

    private func reset() {
        session = nil
        text = ""
        savedText = ""
        initialCaret = nil
        lastSave = nil
        status = .unchanged
        base = SessionManager.SummaryBase(completedAt: nil)
        summaryReplaced = false
        didSave = false
    }
}
