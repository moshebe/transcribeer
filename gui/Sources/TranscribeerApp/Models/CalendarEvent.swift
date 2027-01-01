import Foundation

/// A calendar event as the calendar enricher sees it: a plain value read from
/// EventKit, used both as a match candidate and as the `calendar_event` entry
/// persisted in a session's `meta.json`.
///
/// `attendees` never includes the current user. Their own response lives in
/// `selfStatus`.
struct CalendarEvent: Equatable, Sendable {
    enum ResponseStatus: String, Sendable {
        case accepted, declined, tentative, pending, unknown
    }

    struct Attendee: Equatable, Sendable {
        let name: String?
        let email: String?
        let status: ResponseStatus
    }

    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    let externalID: String?
    let organizerEmail: String?
    let selfStatus: ResponseStatus
    let attendees: [Attendee]
    var organizerName: String?
    var location: String?
    /// The event description after `CalendarAgenda.clean`: no join links,
    /// phone numbers, passcodes or email addresses.
    var agenda: String?
}

/// When a session's calendar event was matched.
enum CalendarMatchStage: String, Sendable {
    /// Recording started; the match used the events in progress.
    case start
    /// Recording stopped; the match used the full recording window.
    case stop
    /// The user asked for a match from the history.
    case manual
    /// The user picked the event by hand. An automatic match never replaces it.
    case user
}

// MARK: - meta.json encoding

extension CalendarEvent {
    private static let plainISOFormatter = ISO8601DateFormatter()

    func dict(matchedAt stage: CalendarMatchStage, using formatter: ISO8601DateFormatter) -> [String: Any] {
        var dict: [String: Any] = [
            "title": title,
            "start": formatter.string(from: start),
            "end": formatter.string(from: end),
            "calendar": calendarTitle,
            "self_status": selfStatus.rawValue,
            "attendees": attendees.map(\.dict),
            "matched_at": stage.rawValue,
        ]
        if isAllDay { dict["all_day"] = true }
        if let externalID { dict["external_id"] = externalID }
        if let organizerEmail { dict["organizer"] = organizerEmail }
        // Written only when set, so a session without them keeps the v0.3 shape.
        if let organizerName, !organizerName.isEmpty { dict["organizer_name"] = organizerName }
        if let location, !location.isEmpty { dict["location"] = location }
        if let agenda, !agenda.isEmpty { dict["agenda"] = agenda }
        return dict
    }

    /// Accepts ISO-8601 dates with or without fractional seconds.
    init?(dict: [String: Any], using formatter: ISO8601DateFormatter) {
        func date(_ key: String) -> Date? {
            guard let raw = dict[key] as? String else { return nil }
            return formatter.date(from: raw) ?? Self.plainISOFormatter.date(from: raw)
        }
        guard let title = dict["title"] as? String, let start = date("start"), let end = date("end")
        else { return nil }
        self.init(
            title: title,
            start: start,
            end: end,
            isAllDay: dict["all_day"] as? Bool ?? false,
            calendarTitle: dict["calendar"] as? String ?? "",
            externalID: dict["external_id"] as? String,
            organizerEmail: dict["organizer"] as? String,
            selfStatus: (dict["self_status"] as? String).flatMap(ResponseStatus.init(rawValue:)) ?? .unknown,
            attendees: (dict["attendees"] as? [[String: Any]] ?? []).map(Attendee.init(dict:)),
            organizerName: dict["organizer_name"] as? String,
            location: dict["location"] as? String,
            agenda: dict["agenda"] as? String,
        )
    }
}

extension CalendarEvent.Attendee {
    var dict: [String: Any] {
        var dict: [String: Any] = ["status": status.rawValue]
        if let name { dict["name"] = name }
        if let email { dict["email"] = email }
        return dict
    }

    init(dict: [String: Any]) {
        self.init(
            name: dict["name"] as? String,
            email: dict["email"] as? String,
            status: (dict["status"] as? String).flatMap(CalendarEvent.ResponseStatus.init(rawValue:)) ?? .unknown,
        )
    }
}
