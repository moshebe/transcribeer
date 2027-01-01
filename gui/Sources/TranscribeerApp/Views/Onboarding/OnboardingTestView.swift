import SwiftUI

/// Last step: a short sound test with live levels of the microphone and the
/// meeting audio, and the list of what is ready. Nothing is recorded.
struct OnboardingTestView: View {
    let config: AppConfig
    let languages: Set<String>
    let services: OnboardingServices

    private var sound: any SoundLevelSource { services.sound }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            meters
            checklist
            Text(hotkeyNote)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .onAppear { services.permissions.startWatching() }
        .task { await startIfAllowed() }
        .onDisappear {
            services.permissions.stopWatching()
            Task { await sound.stop() }
        }
    }

    // MARK: - Meters

    private var meters: some View {
        VStack(alignment: .leading, spacing: 14) {
            meterRow(
                title: "Microphone",
                level: sound.micLevel,
                heard: sound.micHeard,
                problem: sound.micProblem,
                hint: "Say a few words"
            )
            meterRow(
                title: "Meeting audio",
                level: sound.meetingLevel,
                heard: sound.meetingHeard,
                problem: sound.meetingProblem,
                hint: "Play a video or any sound"
            )
            HStack {
                Spacer()
                Button(sound.isRunning ? "Stop Test" : "Start Test") {
                    Task {
                        if sound.isRunning { await sound.stop() } else { await sound.start(audio: config.audio) }
                    }
                }
            }
        }
        .padding(16)
        .pageCard()
    }

    private func meterRow(title: String, level: Float, heard: Bool, problem: String?, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                meterStatus(heard: heard, problem: problem, hint: hint)
                    .font(.callout)
            }
            AudioLevelMeter(level: level, label: "\(title) level")
        }
    }

    @ViewBuilder
    private func meterStatus(heard: Bool, problem: String?, hint: String) -> some View {
        if let problem {
            Text(problem)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.trailing)
        } else if heard {
            Label("Working", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if sound.isRunning {
            Text(hint).foregroundStyle(.secondary)
        } else {
            Text("Not started").foregroundStyle(.secondary)
        }
    }

    // MARK: - Checklist

    private var checklist: some View {
        VStack(spacing: 0) {
            ForEach(checks) { check in
                HStack {
                    Text(check.name).fontWeight(.semibold)
                    Spacer()
                    Text(check.state)
                        .font(.callout)
                        .foregroundStyle(color(check.tone))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
                if check.id != checks.last?.id {
                    Divider().padding(.leading, 16)
                }
            }
        }
        .pageCard()
    }

    private var checks: [OnboardingCheck] {
        let models = OnboardingPlan.speechModels(for: languages, config: config).map { model in
            (model: model, installed: services.models.isInstalled(model), progress: services.models.progress(of: model))
        }
        return OnboardingPlan.checklist(
            microphone: services.permissions.status(for: .microphone),
            systemAudio: services.permissions.status(for: .systemAudio),
            models: models,
            config: config
        )
    }

    private func color(_ tone: OnboardingCheck.Tone) -> Color {
        switch tone {
        case .good: .green
        case .working: .orange
        case .warning: .red
        case .off: .secondary
        }
    }

    private var hotkeyNote: String {
        guard let hotkey = HotkeyDescriptor.parse(config.openAppHotkey) else {
            return "Start a recording from the menu bar icon at any time."
        }
        return "Start a recording from the menu bar icon. Press \(hotkey.displayString) to open Transcribeer."
    }

    // MARK: - Start

    /// Start the test by itself only when macOS will not ask: a prompt must
    /// come from a click. A refused source is skipped and explained.
    private func startIfAllowed() async {
        let statuses = [PermissionKind.microphone, .systemAudio].map(services.permissions.status(for:))
        guard OnboardingPlan.testStartsByItself(statuses: statuses), !sound.isRunning else { return }
        await sound.start(audio: config.audio)
    }
}
