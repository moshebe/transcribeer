import Foundation

/// The page the Settings window shows. Links elsewhere in the app set it
/// before they open the window; the last page is kept for the next launch.
@MainActor
@Observable
final class SettingsRouter {
    static let shared = SettingsRouter()
    static let pageKey = "settingsPage"

    @ObservationIgnored private let defaults: UserDefaults

    var page: SettingsPage {
        didSet { defaults.set(page.rawValue, forKey: Self.pageKey) }
    }

    /// Profile the Prompts page selects when it shows next.
    var requestedProfile: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        page = defaults.string(forKey: Self.pageKey).flatMap(SettingsPage.init(rawValue:)) ?? .pipeline
    }

    func go(to destination: SettingsDestination) {
        if let page = destination.page { self.page = page }
        if let profile = destination.promptProfile { requestedProfile = profile }
    }
}
