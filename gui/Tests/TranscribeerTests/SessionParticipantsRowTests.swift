import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

@Suite("SessionParticipantsRow")
struct SessionParticipantsRowTests {
    @Test
    func summaryPrefixesCountAndMarksMe() {
        let now = Date(timeIntervalSince1970: 1_000)
        let participants = [
            SessionParticipant(name: "Alice", observedAt: now, isHost: true),
            SessionParticipant(name: "Bob", observedAt: now, isMe: true),
            SessionParticipant(name: "Charlie", observedAt: now),
        ]
        // Each name is isolated, and the count stays first with a Hebrew name.
        let names = ["\u{2068}Alice\u{2069}", "\u{2068}Bob\u{2069} (me)", "\u{2068}Charlie\u{2069}"]
        #expect(SessionParticipantsRow.summary(participants) == "\u{200E}3: " + names.joined(separator: ", "))
    }

    @Test
    func summaryEmptyListStillRenders() {
        #expect(SessionParticipantsRow.summary([]) == "\u{200E}0: ")
    }

    @Test
    func tooltipLinesIncludeRoleTags() {
        let now = Date(timeIntervalSince1970: 1_000)
        let participants = [
            SessionParticipant(name: "Alice", observedAt: now, isMe: true, isHost: true),
            SessionParticipant(name: "Bob", observedAt: now, isCoHost: true),
            SessionParticipant(name: "Charlie", observedAt: now, isGuest: true),
            SessionParticipant(name: "Dana", observedAt: now),
        ]
        let expected = """
        • Alice (me, host)
        • Bob (co-host)
        • Charlie (guest)
        • Dana
        """
        #expect(SessionParticipantsRow.tooltip(participants) == expected)
    }
}
