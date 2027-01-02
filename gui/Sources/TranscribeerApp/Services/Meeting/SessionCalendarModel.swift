import Foundation
import os
import SwiftUI
import TranscribeerSessions

/// What the session page passes to its calendar parts.
struct SessionCalendarHooks {
    var provider: any CalendarProvider = EventKitCalendarProvider()
    var autoMatchEnabled = false
    /// Turns on the automatic match in Settings.
    var enableAutoMatch: () -> Void = {}
    /// `meta.json` changed: the page reloads the name and the sidebar.
    var metaChanged: () -> Void = {}
    /// Starts a new summary with the default options.
    var summarizeAgain: () -> Void = {}
    /// Names of people over all meetings.
    var directory = PeopleDirectory.shared
}

extension SessionCalendarHooks {
    /// Hooks for a page that edits `config` and reloads in `changed`.
    init(config: Binding<AppConfig>, changed: @escaping () -> Void) {
        self.init(
            autoMatchEnabled: config.wrappedValue.calendarEnricherEnabled,
            enableAutoMatch: {
                config.wrappedValue.calendarEnricherEnabled = true
                ConfigManager.save(config.wrappedValue)
            },
            metaChanged: changed,
        )
    }
}

/// State of the "Find calendar event" panel and of the meeting context on the
/// session page. Every change goes to `meta.json` at once; the event, the
/// people and the switch are read back from it, so the page never shows a
/// value that is not saved.
@Observable
@MainActor
final class SessionCalendarModel {
    enum Phase: Equatable {
        case idle
        /// Access never asked: explain, then ask.
        case askPermission
        case denied
        case loading
        case loaded
    }

    struct Undo {
        let label: String
        let snapshot: SessionManager.CalendarChoiceSnapshot
        /// The session name right after the choice.
        let nameAfter: String?
    }

    let folder: URL
    let recording: DateInterval
    private let hooks: SessionCalendarHooks
    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "com.transcribeer", category: "calendar-panel")

    private(set) var phase: Phase = .idle
    private(set) var scope: CalendarSuggestions.Scope = .near
    private(set) var suggestions: [CalendarSuggestion] = []
    private(set) var verdict: CalendarSuggestions.Verdict?
    private(set) var hasGoogleAccount = true

    private(set) var event: CalendarEvent?
    private(set) var stage: CalendarMatchStage?
    private(set) var inSummary = false
    private(set) var people: [SessionPeople.Person] = []
    private(set) var hasSummary = false
    /// The text the next summary gets from the calendar, as it will be sent.
    private(set) var summaryPreview: String?
    /// The event title, offered as the name when the user wrote their own.
    private(set) var nameOffer: String?
    private(set) var undo: Undo?
    var offerAutoMatch = false
    /// With an event, the panel shows only that event and its questions
    /// until the user asks for the list ("Choose Another Event").
    private(set) var showsEventList = true
    var offerSummarizeAgain = false

    static let autoMatchOfferedKey = "calendarAutoMatchOffered"

    init(folder: URL, hooks: SessionCalendarHooks, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.hooks = hooks
        self.defaults = defaults
        recording = Self.recordingWindow(folder)
        reload()
    }

    /// The recording time: `startedAt` / `endedAt`, else the folder date and
    /// the audio length (imported and older sessions).
    static func recordingWindow(_ folder: URL) -> DateInterval {
        let meta = SessionManager.readMeta(folder)
        let start = SessionFiles.parseDate(meta["startedAt"]) ?? SessionFiles.creationDate(of: folder)
        let seconds = SessionFiles.parseDate(meta["endedAt"]).map { $0.timeIntervalSince(start) }
            ?? SessionManager.audioDurationSeconds(in: folder)
            ?? 0
        // A minute at least, so an event at the start time still overlaps.
        return DateInterval(start: start, duration: max(seconds, 60))
    }

    func reload() {
        let meta = SessionManager.readMeta(folder)
        event = SessionManager.readCalendarEvent(folder)
        stage = SessionManager.calendarMatchStage(meta)
        inSummary = SessionManager.calendarInSummary(meta)
        people = SessionPeople.people(in: meta, book: hooks.directory.book(for: folder))
        hasSummary = FileManager.default.fileExists(atPath: folder.appendingPathComponent("summary.md").path)
        summaryPreview = (meta[SessionManager.calendarEventKey] as? [String: Any]).flatMap { raw in
            SummaryContext.calendarSection(SummaryContext.EventContext(
                title: raw["title"] as? String ?? "",
                invited: people.compactMap(\.nameWithoutEmail),
                agenda: raw["agenda"] as? String ?? "",
            ))
        }
    }

    // MARK: - Panel

    /// The button was pressed: check access, then list events.
    func open() async {
        showsEventList = event == nil
        switch await hooks.provider.accessState() {
        case .notDetermined: phase = .askPermission
        case .denied: phase = .denied
        case .authorized: await load(scope: scope)
        }
    }

    func allowAccess() async {
        let granted = await hooks.provider.requestAccess()
        if granted {
            await load(scope: scope)
        } else {
            phase = .denied
        }
    }

    func load(scope: CalendarSuggestions.Scope) async {
        self.scope = scope
        phase = .loading
        let window = CalendarSuggestions.searchWindow(for: recording, scope: scope)
        guard let events = await hooks.provider.events(in: window) else {
            phase = await hooks.provider.accessState() == .notDetermined ? .askPermission : .denied
            return
        }
        suggestions = CalendarSuggestions.rank(events, recording: recording, scope: scope)
        verdict = CalendarSuggestions.verdict(for: suggestions, scope: scope)
        hasGoogleAccount = await hooks.provider.hasGoogleAccount()
        phase = .loaded
        logger.info("calendar panel: \(events.count, privacy: .public) event(s)")
    }

    // MARK: - Choices

    func pick(_ suggestion: CalendarSuggestion) {
        let snapshot = SessionManager.calendarChoiceSnapshot(folder)
        let hadEvent = event != nil
        let decision = SessionManager.chooseCalendarEvent(folder, suggestion.event)
        nameOffer = decision == .offer ? suggestion.event.title : nil
        showsEventList = false
        undo = Undo(label: hadEvent ? "Undo Change" : "Undo Match", snapshot: snapshot, nameAfter: sessionName)
        if suggestion.group == .overlapping, !hooks.autoMatchEnabled, !defaults.bool(forKey: Self.autoMatchOfferedKey) {
            offerAutoMatch = true
        }
        changed()
    }

    func removeMatch() {
        let snapshot = SessionManager.calendarChoiceSnapshot(folder)
        SessionManager.removeCalendarMatchByUser(folder)
        nameOffer = nil
        undo = Undo(label: "Undo Remove", snapshot: snapshot, nameAfter: sessionName)
        changed()
        showsEventList = true
    }

    private var sessionName: String? {
        SessionManager.readMeta(folder)["name"] as? String
    }

    func undoLast() {
        guard let undo else { return }
        SessionManager.restoreCalendarChoice(folder, undo.snapshot, nameAfter: undo.nameAfter)
        self.undo = nil
        nameOffer = nil
        changed()
        showsEventList = event == nil
    }

    /// "Choose Another Event" opens the list; "Keep This Event" closes it.
    func showEventList(_ shown: Bool) {
        showsEventList = shown || event == nil
    }

    func acceptNameOffer() {
        SessionManager.useEventTitleAsName(folder)
        nameOffer = nil
        hooks.metaChanged()
    }

    func dismissNameOffer() {
        nameOffer = nil
    }

    func setInSummary(_ enabled: Bool) {
        SessionManager.setCalendarInSummary(folder, enabled)
        changed()
    }

    func answerAutoMatchOffer(enable: Bool) {
        defaults.set(true, forKey: Self.autoMatchOfferedKey)
        offerAutoMatch = false
        if enable { hooks.enableAutoMatch() }
    }

    func summarizeAgain() {
        offerSummarizeAgain = false
        hooks.summarizeAgain()
    }

    // MARK: - People

    func addPerson(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var edits = currentEdits
        guard !edits.added.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        edits.added.append(name)
        save(edits)
    }

    func removePerson(_ person: SessionPeople.Person) {
        var edits = currentEdits
        if person.isAdded {
            edits.added.removeAll { SessionPeople.addedPrefix + $0.lowercased() == person.key }
        } else {
            edits.removed.append(person.key)
            edits.renamed.removeValue(forKey: person.key)
        }
        save(edits)
    }

    /// The name to show for `event`'s organizer, and for a guest in the event list.
    func name(email: String?, name: String?) -> String? {
        let ref = PersonRef(name: name, email: email)
        return hooks.directory.book.name(of: ref)?.text ?? ref.email?.split(separator: "@").first.map(String.init)
    }

    /// A guest with an email gets the new name in every meeting. Without an
    /// email (or outside the sessions folder) the name is for this meeting only.
    func renamePerson(_ person: SessionPeople.Person, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != person.name else { return }
        var edits = currentEdits
        if person.isAdded {
            let key = person.key
            guard let index = edits.added.firstIndex(where: { SessionPeople.addedPrefix + $0.lowercased() == key })
            else { return }
            edits.added[index] = newName
        } else if let email = person.email, let book = hooks.directory.book(for: folder),
                  hooks.directory.change({ $0.rename(book.id(email.lowercased()), to: newName) }) {
            edits.renamed.removeValue(forKey: person.key)
        } else {
            edits.renamed[person.key] = newName
        }
        save(edits)
    }

    private var currentEdits: SessionPeople.Edits {
        SessionPeople.edits(in: SessionManager.readMeta(folder))
    }

    private func save(_ edits: SessionPeople.Edits) {
        SessionManager.setPeopleEdits(folder, edits)
        changed()
    }

    /// Reload, tell the page, and offer a new summary when the old one used other context.
    private func changed() {
        let usedBefore = inSummary
        reload()
        if hasSummary, usedBefore || inSummary { offerSummarizeAgain = true }
        hooks.metaChanged()
    }
}
