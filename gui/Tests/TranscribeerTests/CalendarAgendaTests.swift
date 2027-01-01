import Foundation
import Testing
@testable import TranscribeerApp

/// Agenda cleaning. Every sample is invented.
struct CalendarAgendaTests {
    @Test("The video-call join block is removed and the agenda stays")
    func meetBlock() {
        let raw = """
        Agenda:<br>1. Budget<br>2. Hiring plan<br><br>-::~:~::~:~:~:~:~:~:~:~:~:~:~:~:~:~:~:~:~:~::~:~::-<br>\
        Join with Google Meet: https://meet.google.com/abc-defg-hij<br>Join by phone<br>\
        (US) +1 555-013-2446 PIN: 123 456 789#<br>More phone numbers: https://tel.meet/abc-defg-hij?pin=1<br>\
        Learn more about Meet at: https://support.google.com/a/users/answer/9282720<br>\
        Please do not edit this section.<br>-::~:~::~:~:~:~:~:~:~:~:~:~:~:~:~:~:~:~:~:~::~:~::-
        """
        #expect(CalendarAgenda.clean(raw) == "Agenda:\n1. Budget\n2. Hiring plan")
    }

    @Test("Conference lines, meeting IDs, passcodes and dial-in numbers are removed")
    func conferenceText() {
        let raw = """
        Quarterly review of the support queue.

        Join Zoom Meeting
        https://example.zoom.us/j/5550001111?pwd=abc
        Meeting ID: 555 000 1111
        Passcode: 4821
        One tap mobile
        +15550001234,,5550001111#,,,,*4821# US
        Dial by your location
        Find your local number: https://example.zoom.us/u/abc
        """
        #expect(CalendarAgenda.clean(raw) == "Quarterly review of the support queue.")
    }

    @Test("Email addresses and links inside agenda lines are removed; dates and times stay")
    func emailsAndLinks() {
        let raw = "Prepared by dana@example.com, see https://docs.example.com/x\nDue 2026-11-05 at 10:00, v2.1"
        let cleaned = CalendarAgenda.clean(raw)
        #expect(cleaned == "Prepared by , see\nDue 2026-11-05 at 10:00, v2.1")
        #expect(cleaned?.contains("@") == false)
    }

    @Test("A line about passwords in the agenda stays; a password line does not")
    func passwordWord() {
        let raw = "Discuss the password reset flow\nPassword: hunter2"
        #expect(CalendarAgenda.clean(raw) == "Discuss the password reset flow")
    }

    @Test("Hebrew text stays as written")
    func hebrew() {
        let raw = "סדר יום:\n- תקציב\n- גיוס עובדים\nJoin Zoom Meeting"
        #expect(CalendarAgenda.clean(raw) == "סדר יום:\n- תקציב\n- גיוס עובדים")
    }

    @Test("Hebrew conference lines and passcodes are removed")
    func hebrewConference() {
        let raw = "סקירת התקציב\nהצטרפות באמצעות Google Meet\nמזהה פגישה: 123 456\nקוד גישה: 9988\nסיסמה: abc12"
        #expect(CalendarAgenda.clean(raw) == "סקירת התקציב")
    }

    @Test("HTML entities are decoded and tags removed")
    func html() {
        #expect(CalendarAgenda.clean("<b>R&amp;D</b>&nbsp;sync <a href=\"x\">notes</a>") == "R&D sync notes")
    }

    @Test("A description of only conference text gives nil")
    func onlyBoilerplate() {
        #expect(CalendarAgenda.clean("Join Zoom Meeting\nhttps://example.zoom.us/j/1") == nil)
        #expect(CalendarAgenda.clean(nil) == nil)
        #expect(CalendarAgenda.clean("   \n ") == nil)
    }

    @Test("A long agenda is cut at a word, with an ellipsis")
    func length() throws {
        let raw = String(repeating: "word ", count: 1_000)
        let cleaned = try #require(CalendarAgenda.clean(raw))
        #expect(cleaned.count <= CalendarAgenda.maxLength + 1)
        #expect(cleaned.hasSuffix("word…"))
    }

    @Test("A location that is only a join link is dropped; a room stays")
    func location() {
        #expect(CalendarAgenda.cleanLocation("https://example.zoom.us/j/5550001111") == nil)
        #expect(CalendarAgenda.cleanLocation("Room 3, 2nd floor") == "Room 3, 2nd floor")
        #expect(CalendarAgenda.cleanLocation(nil) == nil)
    }
}
