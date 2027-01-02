import Foundation
import TranscribeerSessions

/// Finds the calendar events of older recordings. `scan` changes nothing: the
/// user sees the matches, and `apply` writes the ones they keep.
enum CalendarPastMatch {
    struct Match: Identifiable, Equatable, Sendable {
        let folder: URL
        let recording: DateInterval
        let name: String
        let event: CalendarEvent
        /// Why the user should look at it first; `nil` for a clear match.
        let doubt: String?
        /// The event title, when it becomes the name of the meeting.
        let newName: String?

        var id: String { folder.path }
    }

    struct Scan: Equatable, Sendable {
        var matches: [Match] = []
        /// Recordings that no event overlaps.
        var withoutEvent = 0
        /// Meetings with no recording time (imports): there is nothing to match.
        var withoutTime = 0
    }

    /// What `apply` changed in one session, for the undo.
    struct Change {
        let folder: URL
        let snapshot: SessionManager.CalendarChoiceSnapshot
        let nameAfter: String?
    }

    /// Recordings shorter than this are mostly tests.
    static let shortRecording: TimeInterval = 3 * 60
    /// A clear match covers at least this part of the recording.
    static let clearShare = 0.5

    /// Newest first. Skips sessions with an event, and sessions whose match
    /// the user removed. `nil` without calendar access.
    static func scan(
        sessionsDir: String,
        events: CalendarEnricher.EventsSource,
        isInUse: @Sendable (URL) async -> Bool,
    ) async -> Scan? {
        var scan = Scan()
        for session in SessionListCache.shared.load(sessionsDir: sessionsDir).sessions {
            if Task.isCancelled { return scan }
            let meta = SessionManager.readMeta(session.path)
            guard meta[SessionManager.calendarEventKey] == nil, !SessionManager.isCalendarChosenByUser(meta),
                  await !isInUse(session.path)
            else { continue }
            guard let recording = recordingTime(session) else {
                scan.withoutTime += 1
                continue
            }
            guard let found = await events(recording) else { return nil }
            if let match = match(session, meta: meta, recording: recording, events: found) {
                scan.matches.append(match)
            } else {
                scan.withoutEvent += 1
            }
        }
        return scan
    }

    /// `nil` without a start time: the folder date of an import says nothing.
    private static func recordingTime(_ session: Session) -> DateInterval? {
        guard let start = session.startedAt,
              let seconds = session.endedAt.map({ $0.timeIntervalSince(start) })
              ?? SessionManager.audioDurationSeconds(in: session.path),
              seconds > 0
        else { return nil }
        return DateInterval(start: start, duration: seconds)
    }

    private static func match(
        _ session: Session,
        meta: [String: Any],
        recording: DateInterval,
        events: [CalendarEvent],
    ) -> Match? {
        guard let event = CalendarEventMatcher.bestMatch(events, start: recording.start, end: recording.end)
        else { return nil }
        let current = meta["name"] as? String ?? ""
        let source = (meta["name_source"] as? String).flatMap(SessionNameSource.init(rawValue:))
        let isRenamed = !event.title.isEmpty && event.title != current
            && SessionManager.shouldReplaceName(current: current, currentSource: source, with: .calendar)
        return Match(
            folder: session.path,
            recording: recording,
            name: session.name,
            event: event,
            doubt: doubt(event, recording: recording, events: events),
            newName: isRenamed ? event.title : nil,
        )
    }

    private static func doubt(_ event: CalendarEvent, recording: DateInterval, events: [CalendarEvent]) -> String? {
        if recording.duration < shortRecording { return "Short recording" }
        let share = CalendarSuggestions.suggestion(for: event, recording: recording).overlapShare
        if share < clearShare { return "Covers \(CalendarSuggestions.percent(share)) of the recording" }
        let hasRival = events.contains { other in
            other != event && CalendarEventMatcher.isEligible(other)
                && CalendarSuggestions.suggestion(for: other, recording: recording).overlapShare == share
                && (other.selfStatus == .accepted || event.selfStatus != .accepted)
        }
        return hasRival ? "Another event at the same time" : nil
    }

    // MARK: - Write

    /// Save the events. Skips a session that got an event since the scan, or
    /// that the pipeline uses now.
    @MainActor
    static func apply(_ matches: [Match], isInUse: (URL) -> Bool) -> [Change] {
        matches.compactMap { match in
            let meta = SessionManager.readMeta(match.folder)
            guard !meta.isEmpty, meta[SessionManager.calendarEventKey] == nil,
                  !SessionManager.isCalendarChosenByUser(meta), !isInUse(match.folder)
            else { return nil }
            let snapshot = SessionManager.calendarChoiceSnapshot(match.folder)
            SessionManager.setCalendarEvent(match.folder, match.event, stage: .manual)
            if match.newName != nil {
                SessionManager.setAutomaticName(match.folder, match.event.title, source: .calendar)
            }
            let name = SessionManager.readMeta(match.folder)["name"] as? String
            return Change(folder: match.folder, snapshot: snapshot, nameAfter: name)
        }
    }

    /// Put the sessions back as they were. An event the user picked since stays.
    @MainActor
    static func undo(_ changes: [Change]) {
        for change in changes {
            guard SessionManager.calendarMatchStage(SessionManager.readMeta(change.folder)) == .manual else { continue }
            SessionManager.restoreCalendarChoice(change.folder, change.snapshot, nameAfter: change.nameAfter)
        }
    }
}

/// State of the "Match Past Meetings" sheet.
@Observable
@MainActor
final class PastMeetingsModel {
    enum Phase: Equatable {
        case scanning
        case noAccess
        case ready
        case done(Int)
    }

    private(set) var phase: Phase = .scanning
    private(set) var scan = CalendarPastMatch.Scan()
    /// Ids of the matches to save.
    var picked: Set<String> = []

    private let sessionsDir: String
    private let events: CalendarEnricher.EventsSource
    private let isInUse: (URL) -> Bool
    private var changes: [CalendarPastMatch.Change] = []

    init(sessionsDir: String, events: @escaping CalendarEnricher.EventsSource, isInUse: @escaping (URL) -> Bool) {
        self.sessionsDir = sessionsDir
        self.events = events
        self.isInUse = isInUse
    }

    func start() async {
        phase = .scanning
        let found = await CalendarPastMatch.scan(sessionsDir: sessionsDir, events: events) { [self] folder in
            await MainActor.run { self.isInUse(folder) }
        }
        guard !Task.isCancelled else { return }
        guard let found else {
            phase = .noAccess
            return
        }
        scan = found
        picked = Set(found.matches.filter { $0.doubt == nil }.map(\.id))
        phase = .ready
    }

    func apply() {
        changes = CalendarPastMatch.apply(scan.matches.filter { picked.contains($0.id) }, isInUse: isInUse)
        phase = .done(changes.count)
        PeopleDirectory.postChange()
    }

    func undo() async {
        CalendarPastMatch.undo(changes)
        changes = []
        PeopleDirectory.postChange()
        await start()
    }
}
