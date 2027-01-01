import Foundation
import Observation
@testable import TranscribeerApp

/// Fakes for the setup: no download, no macOS prompt, no capture and no
/// command-line tool runs.
@Observable @MainActor
final class FakeModelInstaller: SpeechModelInstaller {
    var installed: Set<String> = []
    var progressByID: [String: Double] = [:]
    var failure: Error?
    private(set) var downloads: [String] = []

    func isInstalled(_ model: OnboardingSpeechModel) -> Bool { installed.contains(model.id) }
    func progress(of model: OnboardingSpeechModel) -> Double? { progressByID[model.id] }

    func download(_ model: OnboardingSpeechModel) async throws {
        downloads.append(model.id)
        if let failure { throw failure }
        installed.insert(model.id)
    }
}

@Observable @MainActor
final class FakePermissions: OnboardingPermissionSource {
    var statuses: [PermissionKind: PermissionStatus]
    /// What a request turns the status into, like a click in the macOS prompt.
    var answer: PermissionStatus = .granted
    private(set) var requests: [PermissionKind] = []

    init(_ statuses: [PermissionKind: PermissionStatus] = [:]) {
        self.statuses = statuses
    }

    func status(for kind: PermissionKind) -> PermissionStatus { statuses[kind] ?? .notDetermined }
    func startWatching() {}
    func stopWatching() {}

    func request(_ kind: PermissionKind) async {
        requests.append(kind)
        statuses[kind] = answer
    }
}

struct FakeSummaryDetector: SummaryServiceDetector {
    var result: SummaryDetection

    func detect(ollamaHost _: String) async -> SummaryDetection { result }
}

@Observable @MainActor
final class FakeSoundLevels: SoundLevelSource {
    var micLevel: Float = 0
    var meetingLevel: Float = 0
    var isRunning = false
    var micHeard = false
    var meetingHeard = false
    var micProblem: String?
    var meetingProblem: String?
    /// Levels shown once `start` runs.
    var levelsOnStart: (mic: Float, meeting: Float) = (0.55, 0.4)

    func start(audio _: AppConfig.AudioSettings) async {
        isRunning = true
        micLevel = levelsOnStart.mic
        meetingLevel = levelsOnStart.meeting
        micHeard = micLevel >= SoundLevelThreshold.heard
        meetingHeard = meetingLevel >= SoundLevelThreshold.heard
    }

    func stop() async {
        isRunning = false
        micLevel = 0
        meetingLevel = 0
    }
}

/// Records what the setup stored in the Keychain.
@MainActor
final class FakeKeychain {
    var keys: [APIKeyProvider: String] = [:]
}

@MainActor
func makeFakeServices(
    models: FakeModelInstaller? = nil,
    permissions: FakePermissions? = nil,
    detection: SummaryDetection = .nothing,
    sound: FakeSoundLevels? = nil,
    keychain: FakeKeychain? = nil
) -> OnboardingServices {
    let keychain = keychain ?? FakeKeychain()
    return OnboardingServices(
        models: models ?? FakeModelInstaller(),
        permissions: permissions ?? FakePermissions(),
        summaries: FakeSummaryDetector(result: detection),
        sound: sound ?? FakeSoundLevels(),
        saveAPIKey: { keychain.keys[$0] = $1 },
        hasAPIKey: { keychain.keys[$0] != nil }
    )
}
