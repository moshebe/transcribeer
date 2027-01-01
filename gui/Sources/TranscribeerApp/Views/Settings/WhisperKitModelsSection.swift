import SwiftUI
import TranscribeerCore

/// Transcription-page section for the WhisperKit engine: the model for
/// Hebrew, for English and for the other languages.
struct WhisperKitModelsSection: View {
    @Binding var config: AppConfig
    let save: () -> Void
    let catalog: ModelCatalogService
    let ramWarning: TranscriptionService.RAMWarning?

    var body: some View {
        Section {
            CuratedModelPicker(
                label: "Hebrew",
                language: "he",
                selection: Binding(
                    get: { config.hebrewWhisperModel },
                    set: { config.hebrewWhisperModel = $0; save() },
                ),
                downloader: .shared,
            )
            CuratedModelPicker(
                label: "English",
                language: "en",
                selection: Binding(
                    get: { config.englishWhisperModel },
                    set: { config.englishWhisperModel = $0; save() },
                ),
                downloader: nil,
            )
            generalModelPicker
            if let ramWarning {
                ramWarningRow(ramWarning)
            }
        } header: {
            HStack {
                Text("Models")
                Spacer()
                refreshButton
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("A model downloads the first time it is used (0.1 to 3 GB). "
                    + "Other languages also covers Auto-detect.")
                if let message = catalog.lastError {
                    Text(message).foregroundStyle(.orange)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var generalModelPicker: some View {
        let selected = AppConfig.canonicalWhisperModel(config.whisperModel)
        return Picker("Other languages", selection: Binding(
            get: { selected },
            set: { config.whisperModel = $0; save() },
        )) {
            if catalog.entries.isEmpty {
                Text(selected).tag(selected)
            } else {
                ForEach(catalog.entries) { entry in
                    ModelPickerRow(entry: entry).tag(entry.id)
                }
            }
        }
        .pickerStyle(.menu)
        .disabled(catalog.entries.isEmpty)
    }

    @ViewBuilder private var refreshButton: some View {
        if catalog.isLoading {
            ProgressView().controlSize(.small)
        } else {
            Button {
                Task { await catalog.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh the model list")
            .accessibilityLabel("Refresh the model list")
        }
    }

    private func ramWarningRow(_ warning: TranscriptionService.RAMWarning) -> some View {
        let available = String(format: "%.1f", Double(warning.available) / 1_000_000_000)
        let required = String(format: "%.1f", Double(warning.required) / 1_000_000_000)
        return Label {
            Text("Only \(available) GB of memory is free, and this model needs about \(required) GB. "
                + "A turbo model needs less.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
        }
    }
}
