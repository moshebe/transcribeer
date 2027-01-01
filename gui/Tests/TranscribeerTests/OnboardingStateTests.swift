import Foundation
import Testing
@testable import TranscribeerApp

struct OnboardingStateTests {
    // MARK: - shouldShowOnboarding

    @Test("Fresh install: hasCompletedOnboarding=false → should show onboarding")
    func freshInstallShowsOnboarding() {
        let state = makeState(completed: false, version: "")
        #expect(state.shouldShowOnboarding == true)
    }

    @Test("Completed with current version: should not show onboarding")
    func completedCurrentVersionHidesOnboarding() {
        let state = makeState(completed: true, version: OnboardingState.currentVersion)
        #expect(state.shouldShowOnboarding == false)
    }

    @Test("Completed with old version: should re-show onboarding")
    func completedOldVersionShowsOnboarding() {
        let state = makeState(completed: true, version: "0.9")
        #expect(state.shouldShowOnboarding == true)
    }

    @Test("Not completed with current version: should show onboarding")
    func notCompletedCurrentVersionShowsOnboarding() {
        let state = makeState(completed: false, version: OnboardingState.currentVersion)
        #expect(state.shouldShowOnboarding == true)
    }

    // MARK: - markCompleted

    @Test("markCompleted sets hasCompletedOnboarding and lastOnboardingVersion")
    func markCompletedSetsFlags() {
        let state = makeState(completed: false, version: "")
        state.markCompleted()
        #expect(state.hasCompletedOnboarding == true)
        #expect(state.lastOnboardingVersion == OnboardingState.currentVersion)
        #expect(state.shouldShowOnboarding == false)
    }

    // MARK: - Old users

    @Test("A user who finished the first setup (version 1.0) does not see it again")
    func finishedOldSetupStaysHidden() {
        let state = makeState(completed: true, version: "1.0")
        #expect(state.shouldShowOnboarding == false)
    }

    // MARK: - Leave and come back

    @Test("The step and the languages are kept when the setup is opened again")
    func progressIsKept() throws {
        let defaults = try makeDefaults()
        let first = OnboardingState(defaults: defaults, preferredLanguages: ["en-US"])
        first.step = .permissions
        first.selectedLanguages = ["he"]

        let second = OnboardingState(defaults: defaults, preferredLanguages: ["en-US"])
        #expect(second.step == .permissions)
        #expect(second.selectedLanguages == ["he"])
        #expect(second.shouldShowOnboarding == true)
    }

    @Test("Finishing starts the next run at the welcome step")
    func markCompletedResetsStep() throws {
        let state = OnboardingState(defaults: try makeDefaults())
        state.step = .test
        state.markCompleted()
        #expect(state.step == .welcome)
    }

    @Test("Running the setup again from Settings keeps the user finished")
    func rerunKeepsCompletion() throws {
        let state = OnboardingState(defaults: try makeDefaults())
        state.markCompleted()
        state.step = .summaries
        state.resetForRerun()
        #expect(state.step == .welcome)
        #expect(state.shouldShowOnboarding == false)
    }

    @Test("A saved step that no longer exists opens the welcome step")
    func unknownStepFallsBack() throws {
        let defaults = try makeDefaults()
        defaults.set(99, forKey: "onboardingStep")
        #expect(OnboardingState(defaults: defaults).step == .welcome)
    }

    // MARK: - selectedLanguages

    @Test("Default languages: English, and Hebrew when the Mac lists Hebrew")
    func defaultLanguages() throws {
        let english = OnboardingState(defaults: try makeDefaults(), preferredLanguages: ["en-US", "fr"])
        #expect(english.selectedLanguages == ["en"])
        let hebrew = OnboardingState(defaults: try makeDefaults(), preferredLanguages: ["en-US", "he-IL"])
        #expect(hebrew.selectedLanguages == ["en", "he"])
    }

    // MARK: - Helpers

    /// Creates a standalone `OnboardingState` backed by an isolated `UserDefaults` suite
    /// so tests don't pollute the real defaults or each other.
    private func makeState(completed: Bool, version: String) -> OnboardingState {
        let suiteName = "com.transcribeer.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)
        defaults?.set(completed, forKey: "hasCompletedOnboarding")
        defaults?.set(version, forKey: "lastOnboardingVersion")
        return OnboardingState(defaults: defaults ?? .standard)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "com.transcribeer.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}

// MARK: - Hebrew model badge

struct OnboardingModelRowTests {
    @Test("A failed download offers Try again instead of a spinner")
    func failedDownloadOffersRetry() {
        let badge = OnboardingModelsView.rowState(isInstalled: false, progress: nil, started: false, failed: true)
        #expect(badge == .retry)
    }

    struct BadgeCase: Sendable {
        let installed: Bool
        let progress: Double?
        let started: Bool
        let expected: OnboardingModelsView.RowState
    }

    @Test("Badge states",
          arguments: [
              BadgeCase(installed: true, progress: nil, started: false, expected: .installed),
              BadgeCase(installed: false, progress: 0.5, started: true, expected: .progress(0.5)),
              BadgeCase(installed: false, progress: nil, started: true, expected: .waiting),
              BadgeCase(installed: false, progress: nil, started: false, expected: .download),
          ])
    func badge(_ testCase: BadgeCase) {
        let badge = OnboardingModelsView.rowState(
            isInstalled: testCase.installed,
            progress: testCase.progress,
            started: testCase.started,
            failed: false,
        )
        #expect(badge == testCase.expected)
    }
}
