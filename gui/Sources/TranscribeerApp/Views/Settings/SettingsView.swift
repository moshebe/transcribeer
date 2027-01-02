import SwiftUI

/// Root of the Settings window: the page list on the left and the selected
/// page on the right. The columns have fixed widths, so the window keeps the
/// size the user gives it.
struct SettingsView: View {
    @Binding var config: AppConfig
    var transcriptionService: TranscriptionService?
    var onboardingState: OnboardingState?
    var applyHotkey: ((AppConfig) -> Void)?
    /// Queues the outlines for older meetings (Summarization page), and
    /// gives the transcription service when none is passed.
    var runner: PipelineRunner?

    @State private var router = SettingsRouter.shared

    static let sidebarWidth: CGFloat = 190

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $router.page)
                .frame(width: Self.sidebarWidth)
            Divider()
            SettingsPageView(page: router.page) { page }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: SettingsWindow.minSize.width, minHeight: SettingsWindow.minSize.height)
        .environment(router)
        .navigationTitle(router.page.title)
        .background(SettingsWindowConfigurator())
        .overlay(alignment: .bottomLeading) {
            if AppBuild.isDevBuild { DevBadge().padding(8) }
        }
        .onAppear { DockVisibility.windowDidAppear() }
        .onDisappear { DockVisibility.windowDidDisappear() }
    }

    @ViewBuilder private var page: some View {
        switch router.page {
        case .pipeline:
            PipelineSettingsView(
                config: $config,
                save: save,
                onboardingState: onboardingState,
                isInUse: { runner?.isSessionInUse($0) ?? false },
            )
        case .audio:
            AudioSettingsView(config: $config)
        case .transcription:
            TranscriptionSettingsView(
                config: $config,
                save: save,
                transcriptionService: transcriptionService ?? runner?.transcriptionService,
            )
        case .summarization:
            SummarizationSettingsView(config: $config, save: save, runner: runner)
        case .prompts:
            PromptsSettingsView()
        case .people:
            PeopleSettingsView(sessionsDir: config.expandedSessionsDir)
        case .hotkeys:
            HotkeySettingsView(config: $config, save: save, applyHotkey: applyHotkey ?? { _ in })
        case .integrations:
            IntegrationsSettingsView(config: $config, save: save)
        case .storage:
            StorageSettingsView(config: $config, save: save)
        case .usage:
            UsageSettingsView(config: $config, save: save)
        }
    }

    private func save() {
        ConfigManager.save(config)
    }
}
