import Foundation
import Testing
@testable import TranscribeerApp

struct PendingDeliveryTests {
    @Test("A value that arrives before the handler is delivered when it is installed, in order")
    func queuedUntilHandler() {
        let inbox = PendingDelivery<Int>()
        inbox.deliver(1)
        inbox.deliver(2)
        var received: [Int] = []

        inbox.setHandler { received.append($0) }

        #expect(received == [1, 2])
    }

    @Test("After the handler exists, values go straight through and are not kept")
    func directAfterHandler() {
        let inbox = PendingDelivery<Int>()
        var received: [Int] = []
        inbox.setHandler { received.append($0) }
        inbox.deliver(3)

        var second: [Int] = []
        inbox.setHandler { second.append($0) }

        #expect(received == [3])
        #expect(second.isEmpty)
    }

    @Test("A completion action from a cold-start click survives until the scene is ready")
    func completionActionNotDropped() {
        let inbox = PendingDelivery<CompletionAction>()
        inbox.deliver(.primary(sessionPath: "/tmp/s"))
        var received: [CompletionAction] = []

        inbox.setHandler { received.append($0) }

        #expect(received == [.openInHistory(sessionPath: "/tmp/s")])
    }
}

struct SessionSearchTests {
    @Test("Empty query matches everything. Match ignores case")
    func matching() {
        #expect(SessionSearch.matches(name: "Weekly Sync", query: ""))
        #expect(SessionSearch.matches(name: "Weekly Sync", query: "sYnC"))
        #expect(!SessionSearch.matches(name: "Weekly Sync", query: "retro"))
    }

    @Test("Title match ignores diacritics; a content hit keeps a row listed")
    func diacriticsAndContentHits() {
        #expect(SessionSearch.matches(name: "Café Sync", query: "cafe"))
        #expect(SessionSearch.matches(name: "Weekly Sync", query: "   "))
        #expect(!SessionSearch.matches(name: "Weekly Sync", query: "budget"))
        #expect(SessionSearch.matches(name: "Weekly Sync", query: "budget", hasContentHit: true))
    }

    @Test("A search text is kept when the session is visible through a content hit")
    func keepsFilterForContentHit() {
        #expect(SessionSearch.searchText("budget", keepingVisible: "Weekly Sync", hasContentHit: true) == "budget")
        #expect(SessionSearch.searchText("budget", keepingVisible: "Weekly Sync", hasContentHit: false).isEmpty)
    }

    @Test("A filter that hides the target session is cleared")
    func clearsHidingFilter() {
        #expect(SessionSearch.searchText("retro", keepingVisible: "Weekly Sync").isEmpty)
    }

    @Test("A filter that still shows the target session is kept")
    func keepsMatchingFilter() {
        #expect(SessionSearch.searchText("sync", keepingVisible: "Weekly Sync") == "sync")
        #expect(SessionSearch.searchText("", keepingVisible: "Weekly Sync").isEmpty)
    }

    @Test("A finished search with no rows shows the no-results state")
    func noResults() {
        #expect(SessionSearch.showsNoResults(query: "budget", visibleCount: 0, searchedQuery: "budget"))
        // Rows are listed.
        #expect(!SessionSearch.showsNoResults(query: "budget", visibleCount: 2, searchedQuery: "budget"))
        // The content search for this query has not finished yet.
        #expect(!SessionSearch.showsNoResults(query: "budget", visibleCount: 0, searchedQuery: "budg"))
        // No query.
        #expect(!SessionSearch.showsNoResults(query: "  ", visibleCount: 0, searchedQuery: ""))
    }
}

struct CopyAvailabilityTests {
    @Test(
        "Copy needs text and no run in progress",
        arguments: [
            ("text", false, true),
            ("text", true, false),
            ("", false, false),
            ("  \n", false, false),
        ]
    )
    func canCopy(text: String, busy: Bool, expected: Bool) {
        #expect(CopyButton.canCopy(text: text, isBusy: busy) == expected)
    }
}

@MainActor
struct PermissionsProbeInjectionTests {
    @Test("refresh reads the system audio state from the injected preflight")
    func usesInjectedPreflight() {
        let probe = PermissionsProbe()
        var calls = 0
        probe.systemAudioPreflight = { calls += 1; return 0 }
        probe.refresh()
        #expect(probe.systemAudio == .granted)

        probe.systemAudioPreflight = { calls += 1; return nil }
        probe.refresh()
        #expect(probe.systemAudio == .unknown)
        #expect(calls == 2)
    }
}
