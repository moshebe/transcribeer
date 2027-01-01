import Foundation
import TranscribeerCore

// MARK: - Speech models

/// Downloads the speech models the setup offers. Tests and pictures use a
/// fake, so they never start a download.
@MainActor
protocol SpeechModelInstaller: AnyObject {
    func isInstalled(_ model: OnboardingSpeechModel) -> Bool
    /// Fraction done while the model downloads, else `nil`.
    func progress(of model: OnboardingSpeechModel) -> Double?
    func download(_ model: OnboardingSpeechModel) async throws
}

/// Hebrew models come from `HebrewModelDownloader`; the English model comes
/// from the WhisperKit model hub through `TranscriptionService`.
@Observable @MainActor
final class LiveSpeechModelInstaller: SpeechModelInstaller {
    private let hebrew: HebrewModelDownloader
    private let transcription: TranscriptionService
    /// Models whose download finished while the setup was open. A file
    /// check is not observable, so this makes the row update.
    private var finished: Set<String> = []

    init(hebrew: HebrewModelDownloader, transcription: TranscriptionService) {
        self.hebrew = hebrew
        self.transcription = transcription
    }

    func isInstalled(_ model: OnboardingSpeechModel) -> Bool {
        if finished.contains(model.id) { return true }
        if let entry = model.hebrewEntry { return hebrew.isInstalled(entry) }
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".transcribeer/models", isDirectory: true)
        return WhisperModelCache.folder(variant: model.id, repo: nil, downloadBase: base) != nil
    }

    func progress(of model: OnboardingSpeechModel) -> Double? {
        if let entry = model.hebrewEntry {
            return hebrew.currentDownload?.id == entry.id ? hebrew.progress ?? 0 : nil
        }
        guard let activity = transcription.modelLoadActivity, activity.modelName == model.id else { return nil }
        if case let .downloading(fraction) = activity.phase { return fraction ?? 0 }
        return nil
    }

    func download(_ model: OnboardingSpeechModel) async throws {
        if let entry = model.hebrewEntry {
            try await hebrew.download(entry)
        } else {
            let stateBefore = transcription.modelState
            _ = try await transcription.ensureModelOnDisk(model.id, repo: nil)
            // A download alone leaves the "downloading" state set; a load
            // clears it. Put back the state from before, unless a
            // transcription started to load a model in the meantime.
            if transcription.modelLoadActivity?.modelName == model.id {
                transcription.modelLoadActivity = nil
                transcription.modelState = stateBefore
            }
        }
        finished.insert(model.id)
    }
}

// MARK: - Summary services

/// Finds the summary services on this Mac. Tests use a fake, so they never
/// run a real command-line tool.
protocol SummaryServiceDetector: Sendable {
    func detect(ollamaHost: String) async -> SummaryDetection
}

/// Asks each subscription tool if it is signed in (the same check as
/// Settings) and asks Ollama for its models.
struct LiveSummaryServiceDetector: SummaryServiceDetector {
    func detect(ollamaHost: String) async -> SummaryDetection {
        async let ollama = SummarizationCatalog.ollamaModelsIfRunning(host: ollamaHost)
        var ready: [SubscriptionCLI] = []
        for tool in SubscriptionCLI.allCases where await tool.status().isReady {
            ready.append(tool)
        }
        return await SummaryDetection(readyTools: ready, ollamaModels: ollama)
    }
}

// MARK: - Environment

/// Everything the setup talks to outside the app's own state.
@MainActor
struct OnboardingServices {
    var models: any SpeechModelInstaller
    var permissions: any OnboardingPermissionSource
    var summaries: any SummaryServiceDetector
    var sound: any SoundLevelSource
    /// Stores an API key in the Keychain.
    var saveAPIKey: (APIKeyProvider, String) -> Void
    /// `true` when a key for the service is already stored.
    var hasAPIKey: (APIKeyProvider) -> Bool

    static func live(transcription: TranscriptionService) -> Self {
        let probe = PermissionsProbe()
        return Self(
            models: LiveSpeechModelInstaller(hebrew: .shared, transcription: transcription),
            permissions: probe,
            summaries: LiveSummaryServiceDetector(),
            sound: SoundCheck(permissions: probe),
            saveAPIKey: { provider, key in KeychainHelper.setAPIKey(backend: provider.rawValue, key: key) },
            hasAPIKey: { KeychainHelper.getAPIKey(backend: $0.rawValue) != nil }
        )
    }
}
