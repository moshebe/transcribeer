import Foundation
import Testing
@testable import TranscribeerApp

/// Links in the app open the Settings page they are about.
@MainActor
struct SettingsRouterTests {
    private func makeDefaults() throws -> UserDefaults {
        let suite = "settings-router-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("Each link names its page", arguments: [
        (SettingsDestination.editProfiles(selected: nil), SettingsPage.prompts),
        (.editProfiles(selected: "standup"), .prompts),
        (.concurrencyLimits, .pipeline),
        (.transcriptionModels, .transcription),
    ])
    func destinationPage(destination: SettingsDestination, page: SettingsPage) throws {
        let router = SettingsRouter(defaults: try makeDefaults())
        router.page = .storage
        router.go(to: destination)
        #expect(router.page == page)
    }

    @Test("The queue's Change link opens the limits on the Pipeline page")
    func queueLink() {
        #expect(QueueView.settingsDestination == .concurrencyLimits)
        #expect(QueueView.settingsDestination.page == .pipeline)
    }

    @Test("Edit Profiles selects the profile of the summary options")
    func editProfilesSelectsProfile() throws {
        let router = SettingsRouter(defaults: try makeDefaults())
        router.go(to: .editProfiles(selected: "standup"))
        #expect(router.requestedProfile == "standup")
    }

    @Test("The menu, the toolbar and ⌘, open the page seen last")
    func lastPageStays() throws {
        let defaults = try makeDefaults()
        let router = SettingsRouter(defaults: defaults)
        router.page = .hotkeys
        router.go(to: .lastPage)
        #expect(router.page == .hotkeys)
        #expect(router.requestedProfile == nil)
        // A new launch starts on the same page.
        #expect(SettingsRouter(defaults: defaults).page == .hotkeys)
    }

    @Test("An unknown saved page falls back to Pipeline")
    func unknownSavedPage() throws {
        let defaults = try makeDefaults()
        defaults.set("removed-page", forKey: SettingsRouter.pageKey)
        #expect(SettingsRouter(defaults: defaults).page == .pipeline)
    }

    @Test("Every page has a title, a line about it and a symbol")
    func pagesHaveText() {
        for page in SettingsPage.allCases {
            #expect(!page.title.isEmpty)
            #expect(!page.subtitle.isEmpty)
            #expect(!page.symbol.isEmpty)
        }
    }
}
