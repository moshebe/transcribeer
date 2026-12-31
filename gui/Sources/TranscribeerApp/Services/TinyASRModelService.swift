import Foundation
import os
import TranscribeerCore

/// State of the TinyASR model files for the settings view: which models are on
/// disk, and the progress of a download the user started.
///
/// Transcription downloads a missing model by itself; this service lets the
/// user download before a meeting, and delete a model to free disk space.
@Observable @MainActor
final class TinyASRModelService {
    /// One instance for the app, so a download keeps its progress when the
    /// settings view goes away and comes back.
    static let shared = TinyASRModelService()

    private static let logger = Logger(subsystem: "com.transcribeer", category: "TinyASRModelService")

    private(set) var installed: Set<String> = []
    /// Download fraction 0…1 by model id.
    private(set) var downloads: [String: Double] = [:]
    var errorMessage: String?

    private let store: TinyASRModelStore

    init(store: TinyASRModelStore = .init()) {
        self.store = store
    }

    func refresh() {
        installed = Set(TinyASRModelCatalog.models.filter(store.isInstalled).map(\.id))
    }

    func download(_ model: TinyASRModel) async {
        guard downloads[model.id] == nil else { return }
        downloads[model.id] = 0
        defer {
            downloads[model.id] = nil
            refresh()
        }
        do {
            // The language detection file comes with the first model, so
            // Auto-detect works offline after one download.
            let files = [TinyASRModelCatalog.vad, TinyASRModelCatalog.languageID, model.file]
            try await store.ensureInstalled(files) { fraction in
                Task { @MainActor in
                    guard self.downloads[model.id] != nil else { return }
                    self.downloads[model.id] = fraction
                }
            }
        } catch is CancellationError {
            return
        } catch {
            Self.logger.error("download failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    func remove(_ model: TinyASRModel) {
        do {
            try store.remove(model)
        } catch {
            Self.logger.error("delete failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = "Could not delete the \(model.displayName) model: \(error.localizedDescription)"
        }
        refresh()
    }
}
