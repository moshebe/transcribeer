import SwiftUI
import TranscribeerCore

/// Settings section for the TinyASR backend: one row for each model, with its
/// download state.
struct TinyASRSettingsSection: View {
    @State private var service = TinyASRModelService.shared

    var body: some View {
        Section {
            ForEach(TinyASRModelCatalog.models) { model in
                TinyASRModelRow(
                    model: model,
                    isInstalled: service.installed.contains(model.id),
                    progress: service.downloads[model.id],
                    onDownload: { Task { await service.download(model) } },
                    onDelete: { service.remove(model) },
                )
            }
        } header: {
            Text("TinyASR models")
        } footer: {
            Text(
                "Runs on this Mac's CPU. No data leaves the machine. A model is about 35 MB and "
                + "transcribes an hour of audio in less than a minute. A missing model downloads on "
                + "first use. TinyASR does not separate the remote speakers: the transcript labels "
                + "your microphone and the other side of the call."
            )
            .foregroundStyle(.secondary)
        }
        .task { service.refresh() }
        .alert("TinyASR", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(service.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { service.errorMessage != nil },
            set: { if !$0 { service.errorMessage = nil } },
        )
    }
}

// MARK: - Row

private struct TinyASRModelRow: View {
    let model: TinyASRModel
    let isInstalled: Bool
    let progress: Double?
    let onDownload: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.displayName)
                    if isInstalled {
                        Text("downloaded").modifier(SettingsBadgeStyle(tint: .green))
                    }
                }
                Text(sizeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let progress {
            ProgressView(value: progress)
                .frame(width: 90)
                .accessibilityLabel("Downloading \(model.displayName)")
        } else if isInstalled {
            Button("Delete", role: .destructive, action: onDelete)
                .controlSize(.small)
                .accessibilityLabel("Delete the \(model.displayName) model")
        } else {
            Button("Download", action: onDownload)
                .controlSize(.small)
                .accessibilityLabel("Download the \(model.displayName) model")
        }
    }

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: model.file.sizeBytes, countStyle: .file)
    }
}
