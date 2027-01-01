import Foundation

/// Persists the setup progress: whether it is done, the step the user is on
/// and the languages they picked, so the user can leave and come back.
///
/// Backed by `UserDefaults.standard`. Observed by any view that needs to know
/// whether the setup should be presented or has already been completed.
@Observable final class OnboardingState {
    // MARK: - Constants

    /// Keep "1.0": users who finished the first setup must not see it again.
    /// Raise it only when a new step needs every user's answer.
    static let currentVersion = "1.0"

    private enum Keys {
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let lastOnboardingVersion = "lastOnboardingVersion"
        static let step = "onboardingStep"
        static let languages = "onboardingLanguages"
    }

    // MARK: - Private storage

    @ObservationIgnored private let defaults: UserDefaults

    // MARK: - Persisted state

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    var lastOnboardingVersion: String {
        didSet { defaults.set(lastOnboardingVersion, forKey: Keys.lastOnboardingVersion) }
    }

    /// The step on screen. Saved, so a closed window opens at the same step.
    var step: OnboardingStep {
        didSet { defaults.set(step.rawValue, forKey: Keys.step) }
    }

    /// Languages the user speaks in meetings (`en`, `he`).
    var selectedLanguages: Set<String> {
        didSet { defaults.set(selectedLanguages.sorted(), forKey: Keys.languages) }
    }

    // MARK: - Derived

    var shouldShowOnboarding: Bool {
        !hasCompletedOnboarding || lastOnboardingVersion != Self.currentVersion
    }

    // MARK: - Init

    /// Creates an `OnboardingState` backed by `UserDefaults.standard`.
    convenience init() {
        self.init(defaults: .standard)
    }

    /// Creates an `OnboardingState` backed by the supplied `UserDefaults`.
    /// Inject a custom suite in tests to avoid polluting the real defaults.
    init(defaults: UserDefaults, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.defaults = defaults
        self.hasCompletedOnboarding = defaults.bool(forKey: Keys.hasCompletedOnboarding)
        self.lastOnboardingVersion = defaults.string(forKey: Keys.lastOnboardingVersion) ?? ""
        self.step = OnboardingStep(rawValue: defaults.integer(forKey: Keys.step)) ?? .welcome
        let saved = defaults.stringArray(forKey: Keys.languages).map(Set.init) ?? []
        self.selectedLanguages = saved.isEmpty
            ? OnboardingPlan.defaultLanguages(preferredLanguages: preferredLanguages)
            : saved
    }

    // MARK: - Actions

    /// The user finished or skipped the setup. The next run starts at the top.
    func markCompleted() {
        hasCompletedOnboarding = true
        lastOnboardingVersion = Self.currentVersion
        step = .welcome
    }

    /// Start the setup again from Settings. A user who finished it stays
    /// finished, so closing the window half way does not show it at launch.
    func resetForRerun() {
        step = .welcome
    }
}
