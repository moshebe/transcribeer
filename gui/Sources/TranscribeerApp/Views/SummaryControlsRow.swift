import SwiftUI

/// Options strip above the summary body: one "focus" field and three
/// option chips (prompt profile, model, output language). They apply to the
/// next summary only, so the app-wide defaults in Settings stay untouched.
/// While the LLM is streaming, the focus field shows a live MM:SS timer.
struct SummaryControlsRow: View {
    let profiles: [String]
    let modelOptions: [SummaryModelOption]
    let isBusy: Bool
    let summaryStartedAt: Date?

    @Binding var selectedProfile: String
    @Binding var selectedModel: SummaryModelOption?
    @Binding var language: TranscriptionLanguage
    @Binding var focus: String

    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            focusBox
            profileChip
            modelChip
            languageChip
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    // MARK: - Focus

    private var focusBox: some View {
        HStack(spacing: 8) {
            if isBusy {
                timerBadge
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                TextField("Focus the summary on… (hiring, Q3 roadmap)", text: $focus)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .help("One-off instructions added to the prompt for this summary only")
                    .onSubmit(onSubmit)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: Self.controlHeight, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Chips

    private var profileChip: some View {
        chip(
            title: selectedProfile,
            systemImage: "text.alignleft",
            help: "Prompt profile for this summary",
        ) {
            Picker("Profile", selection: $selectedProfile) {
                ForEach(profiles, id: \.self) { profile in
                    Text(profile).tag(profile)
                }
            }
        }
    }

    private var modelChip: some View {
        chip(
            title: selectedModel?.shortLabel ?? "Model",
            systemImage: "cpu",
            help: "Model for this summary. It does not change the app-wide default.",
        ) {
            Picker("Model", selection: $selectedModel) {
                ForEach(groups, id: \.backend) { group in
                    Section(group.backend.displayName) {
                        ForEach(group.options) { option in
                            Text(option.shortLabel).tag(Optional(option))
                        }
                    }
                }
            }
        }
    }

    private var languageChip: some View {
        chip(
            title: Self.languageTitle(language),
            systemImage: "globe",
            help: "Output language for the next summary",
        ) {
            Picker("Summary language", selection: $language) {
                ForEach(TranscriptionLanguage.allCases) { option in
                    Text(Self.languageTitle(option)).tag(option)
                }
            }
        }
    }

    static func languageTitle(_ language: TranscriptionLanguage) -> String {
        language == .auto ? "Same as transcript" : language.displayName
    }

    private static let controlHeight: CGFloat = 30

    /// One option as a quiet capsule: icon, current value, chevron. The menu
    /// holds an inline picker, so the selected item has a check mark.
    private func chip(
        title: String,
        systemImage: String,
        help: String,
        @ViewBuilder picker: () -> some View
    ) -> some View {
        Menu {
            picker()
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 160)
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.controlHeight)
            .background(.quaternary.opacity(0.5), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .disabled(isBusy)
    }

    /// Live MM:SS counter that replaces the focus field while the model is
    /// streaming. `TimelineView` refreshes the counter without re-evaluating
    /// the rest of the row every tick.
    private var timerBadge: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if let startedAt = summaryStartedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text("Summarizing… \(elapsedMMSS(since: startedAt, now: context.date))")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Summarizing…")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// Options grouped by backend for the model picker's section headers.
    /// Iterates `LLMBackend.allCases` so section order is stable regardless
    /// of the incoming array's sort.
    private var groups: [(backend: LLMBackend, options: [SummaryModelOption])] {
        let grouped = Dictionary(grouping: modelOptions, by: \.backend)
        return LLMBackend.allCases.compactMap { backend in
            guard let options = grouped[backend], !options.isEmpty else { return nil }
            return (backend, options)
        }
    }

    private func elapsedMMSS(since start: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
