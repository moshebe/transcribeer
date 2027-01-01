import Foundation

enum CalendarAccessState: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
}

/// The calendar as the "Find calendar event" panel uses it. The app uses
/// `EventKitCalendarProvider`; tests and the screenshot harness pass a fake,
/// so they never read a real calendar or show the permission prompt.
protocol CalendarProvider: Sendable {
    func accessState() async -> CalendarAccessState
    /// Shows the system prompt the first time. Returns whether access is granted.
    func requestAccess() async -> Bool
    /// `nil` without access.
    func events(in window: DateInterval) async -> [CalendarEvent]?
    func hasGoogleAccount() async -> Bool
}

/// Every calendar in the macOS Calendar app (Google accounts included).
/// The manual search ignores `calendar_names`: that setting narrows the
/// automatic match, and the user can see and judge every event here.
struct EventKitCalendarProvider: CalendarProvider {
    func accessState() async -> CalendarAccessState {
        CalendarEventReader.accessState
    }

    func requestAccess() async -> Bool {
        await CalendarEventReader.shared.requestAccess()
    }

    func events(in window: DateInterval) async -> [CalendarEvent]? {
        await CalendarEventReader.shared.events(in: window, calendarNames: [])
    }

    func hasGoogleAccount() async -> Bool {
        await CalendarEventReader.shared.hasGoogleAccount()
    }
}
