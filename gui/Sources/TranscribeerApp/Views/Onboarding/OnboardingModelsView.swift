import SwiftUI

/// Third step: the speech models for the picked languages. The Hebrew model
/// starts to download at once, because Hebrew needs it to work well; the
/// English model downloads on request or at the first recording.
struct OnboardingModelsView: View {
    let models: [OnboardingSpeechModel]
    let backend: TranscriptionBackend
    let installer: any SpeechModelInstaller

    @State private var started: Set<String> = []
    @State private var errors: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PlaceBadge(place: backend.isLocal ? .thisMac : .cloud(backend.displayName))
            VStack(spacing: 0) {
                ForEach(models) { model in
                    row(model)
                    if model.id != models.last?.id {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .pageCard()
            Text(footnote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await startHebrewDownload() }
    }

    private var footnote: String {
        if backend != .whisperkit {
            return "Transcription now uses \(backend.displayName). These models are for Local (WhisperKit), "
                + "which you can pick in Settings > Transcription."
        }
        return "Models are saved in ~/.transcribeer/models and are used for every recording. "
            + "A model that is not downloaded yet downloads at the first recording."
    }

    // MARK: - Row

    private func row(_ model: OnboardingSpeechModel) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).fontWeight(.semibold)
                Text("\(model.note) · about \(model.sizeText)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let error = errors[model.id] {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            status(model)
        }
        .padding(16)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func status(_ model: OnboardingSpeechModel) -> some View {
        switch Self.rowState(
            isInstalled: installer.isInstalled(model),
            progress: installer.progress(of: model),
            started: started.contains(model.id),
            failed: errors[model.id] != nil
        ) {
        case .installed:
            Label("Ready", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .progress(fraction):
            HStack(spacing: 8) {
                ProgressView(value: fraction)
                    .frame(width: 130)
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.callout)
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.title) model downloading")
            .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
        case .waiting:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Starting download")
        case .download:
            Button("Download now") { Task { await download(model) } }
        case .retry:
            Button("Try again") { Task { await download(model) } }
        }
    }

    /// What a model row shows on its right side.
    enum RowState: Equatable {
        case installed
        case progress(Double)
        case waiting
        case download
        case retry
    }

    /// A failed download resets `started`, so the row offers Try again and
    /// does not show a spinner forever.
    static func rowState(isInstalled: Bool, progress: Double?, started: Bool, failed: Bool) -> RowState {
        if isInstalled { return .installed }
        if let progress { return .progress(progress) }
        if started { return .waiting }
        return failed ? .retry : .download
    }

    // MARK: - Download

    private func startHebrewDownload() async {
        guard backend == .whisperkit,
              let hebrew = models.first(where: { $0.hebrewEntry != nil }),
              !installer.isInstalled(hebrew),
              installer.progress(of: hebrew) == nil
        else { return }
        await download(hebrew)
    }

    private func download(_ model: OnboardingSpeechModel) async {
        started.insert(model.id)
        errors[model.id] = nil
        // Not a child task: the download must go on when the user leaves
        // this step and `.task` is cancelled.
        let job = Task { try await installer.download(model) }
        do {
            try await job.value
        } catch is CancellationError {
            return
        } catch {
            errors[model.id] = error.localizedDescription
        }
        started.remove(model.id)
    }
}

// MARK: - Place badge

/// Shows where a choice runs: on this Mac for free, or at a company.
struct PlaceBadge: View {
    let place: DataPlace

    var body: some View {
        Label(place.label, systemImage: icon)
            .font(.callout.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var icon: String {
        switch place {
        case .thisMac: "lock.laptopcomputer"
        case .cloud: "cloud"
        case .nothing: "minus.circle"
        }
    }

    private var color: Color {
        switch place {
        case .thisMac: .green
        case .cloud: .orange
        case .nothing: .secondary
        }
    }
}
