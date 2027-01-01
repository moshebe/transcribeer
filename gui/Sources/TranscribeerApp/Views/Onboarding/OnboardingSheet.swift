import SwiftUI

/// Root view of the first-run setup: six steps from the welcome to a sound
/// test and the first recording.
///
/// Every choice is written to the config when the user goes on, and the step
/// is saved, so a closed window opens where the user left. Each page is a
/// separate view under `Views/Onboarding/`.
struct OnboardingSheet: View {
    @Bindable var state: OnboardingState
    @Binding var config: AppConfig
    /// Kept in state: the app's scene body builds a new value each time it
    /// runs, and a running sound test must keep its capture.
    @State private var services: OnboardingServices
    let saveConfig: (AppConfig) -> Void
    /// Start a recording with the saved config. The setup closes first.
    let startRecording: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var summaries: OnboardingSummariesModel

    init(
        state: OnboardingState,
        config: Binding<AppConfig>,
        services: OnboardingServices,
        summaries: OnboardingSummariesModel? = nil,
        saveConfig: @escaping (AppConfig) -> Void,
        startRecording: @escaping () -> Void
    ) {
        self.state = state
        _config = config
        _services = State(initialValue: services)
        _summaries = State(initialValue: summaries ?? OnboardingSummariesModel())
        self.saveConfig = saveConfig
        self.startRecording = startRecording
    }

    static let width: CGFloat = 640
    static let height: CGFloat = 590

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            VStack(alignment: .leading, spacing: 20) {
                header
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 32)
            .padding(.top, 4)
            bottomBar
        }
        .frame(width: Self.width, height: Self.height)
        .onDisappear { Task { await services.sound.stop() } }
    }

    // MARK: - Header

    private var topBar: some View {
        HStack {
            Text("Step \(state.step.number) of \(OnboardingStep.allCases.count)")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            if state.step != .test {
                Button("Skip setup") { finish() }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help("Close the setup. Run it again from Settings.")
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(state.step.title)
                .font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var subtitle: String {
        switch state.step {
        case .welcome:
            "Record a meeting, then read the transcript and a short summary. Setup takes about two minutes."
        case .languages:
            "Transcribeer uses a speech model made for each language."
        case .models:
            "They run on this Mac. You can continue while they download."
        case .permissions:
            "macOS asks you once for each. If you say no, the setup goes on and you can turn it on later."
        case .summaries:
            "Transcribeer sends the transcript only to the service you choose."
        case .test:
            "Say a few words and play a video or any sound. Both bars should move."
        }
    }

    // MARK: - Page routing

    @ViewBuilder
    private var page: some View {
        switch state.step {
        case .welcome:
            OnboardingWelcomeView()
        case .languages:
            OnboardingLanguageView(state: state)
        case .models:
            OnboardingModelsView(
                models: OnboardingPlan.speechModels(for: state.selectedLanguages, config: config),
                backend: TranscriptionBackend(rawValue: config.transcriptionBackend) ?? .whisperkit,
                installer: services.models
            )
        case .permissions:
            OnboardingPermissionsView(permissions: services.permissions)
        case .summaries:
            OnboardingSummariesView(
                model: summaries,
                services: services,
                config: config,
                initial: { detection in
                    OnboardingPlan.initialChoice(
                        config: config,
                        detection: detection,
                        keepCurrent: state.hasCompletedOnboarding
                    )
                }
            )
        case .test:
            OnboardingTestView(
                config: config,
                languages: state.selectedLanguages,
                services: services
            )
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if let previous = state.step.previous {
                Button("Back") { go(to: previous) }
                    .keyboardShortcut(.cancelAction)
            }
            Spacer()
            if state.step == .test {
                Button("Done") { finish() }
                Button("Start your first recording") { finishAndRecord() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(continueTitle) { advance() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 32)
        .padding(.vertical, 20)
    }

    private var continueTitle: String {
        state.step == .welcome ? "Get Started" : "Continue"
    }

    private var canContinue: Bool {
        switch state.step {
        case .languages: !state.selectedLanguages.isEmpty
        case .summaries: summaries.canContinue
        default: true
        }
    }

    // MARK: - Navigation

    private func advance() {
        commit(state.step)
        guard let next = state.step.next else { return }
        go(to: next)
    }

    private func go(to step: OnboardingStep) {
        withAnimation(.easeInOut(duration: 0.2)) { state.step = step }
    }

    /// Write what the step chose into the config.
    private func commit(_ step: OnboardingStep) {
        switch step {
        case .languages:
            config.language = OnboardingPlan.configLanguage(for: state.selectedLanguages)
        case .summaries:
            summaries.apply(to: &config, services: services)
        default:
            return
        }
        saveConfig(config)
    }

    private func finish() {
        state.markCompleted()
        Task { await services.sound.stop() }
        dismiss()
    }

    private func finishAndRecord() {
        state.markCompleted()
        Task {
            // The test capture must end before the recorder takes the devices.
            await services.sound.stop()
            startRecording()
        }
        dismiss()
    }
}
