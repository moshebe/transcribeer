import SwiftUI

/// The session tabs and the actions of the open tab.
extension SessionDetailView {
    /// The tabs and the actions of the open tab. The row fits every width the
    /// window allows: the first form that fits is used (`TabActionsStyle`).
    @ViewBuilder
    var tabBar: some View {
        if activeTab == .summary, summaryEdit.isEditing {
            tabBarRow { summaryDoneButton }
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(TabActionsStyle.allCases, id: \.self) { style in
                    tabBarRow { contextualAction(style).labelStyle(TabActionLabelStyle(iconOnly: style != .labels)) }
                }
                // Narrowest: the actions go on a second line.
                VStack(alignment: .leading, spacing: 8) {
                    tabPicker
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        contextualAction(.compact).labelStyle(TabActionLabelStyle(iconOnly: true))
                    }
                }
            }
        }
    }

    private func tabBarRow(@ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 12) {
            tabPicker
            Spacer(minLength: 0)
            actions()
        }
    }

    private var tabPicker: some View {
        Picker("", selection: $activeTab) {
            ForEach(Tab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private func contextualAction(_ style: TabActionsStyle) -> some View {
        switch activeTab {
        case .summary:
            summaryEditButton
            restoreButton(.summarization, busy: isSummarizingThisSession)
            if !summaryText.isEmpty {
                Toggle(
                    "Show Markdown source",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    isOn: $showSummarySource,
                )
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("Show the summary as Markdown text")
            }
            summaryCopyButton
            summaryShareButton
            summaryTabBarAction(iconOnly: style != .labels)
        case .transcript:
            let restoreBusy = isTranscribingThisSession || runner.isFixingSpeakers(session.path)
            if style != .compact { restoreButton(.transcription, busy: restoreBusy) }
            FixSpeakersStatus(runner: runner, session: session.path)
            transcriptCopyButton
            transcriptShareButton
            RetranscribeMenu(
                config: config,
                language: $selectedLanguage,
                canTranscribe: detail.canTranscribe,
                hasTranscript: !detail.transcript.isEmpty,
                onTranscribe: onTranscribe,
                fixSpeakersUnavailable: fixSpeakersUnavailable,
                onFixSpeakers: onFixSpeakers,
                compact: style == .compact,
                onRestorePrevious: style == .compact && detail.restorableStages.contains(.transcription)
                    && !restoreBusy ? { onRestore(.transcription) } : nil,
            )
        case .notes: EmptyView()
        }
    }

    /// Opens the options for another summary. While one is written, it stops it.
    @ViewBuilder
    private func summaryTabBarAction(iconOnly: Bool) -> some View {
        if isSummarizingThisSession {
            ProgressView().controlSize(.small)
            if let summaryStartedAt {
                Text(summaryStartedAt, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Summarizing")
            }
            Button("Cancel", action: triggerSummarize)
                .help("Cancel the current summary")
        } else if !detail.summary.isEmpty {
            Button { summaryOptionsOpen.toggle() } label: {
                if iconOnly {
                    Label("Summarize Again…", systemImage: "arrow.clockwise")
                } else {
                    Text("Summarize Again…")
                }
            }
                .disabled(!detail.canSummarize)
                .help(detail.canSummarize ? "Choose a focus, a profile, a model and a language" : "Transcribe first")
        }
    }
}
