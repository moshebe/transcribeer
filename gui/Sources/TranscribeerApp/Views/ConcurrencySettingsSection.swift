import SwiftUI

/// Pipeline-tab section: how many transcriptions and summaries run at once
/// for each place where the work runs. Saves at once, like the other toggles.
struct ConcurrencySettingsSection: View {
    @Binding var config: AppConfig
    let save: () -> Void

    /// API calls one long two-source recording sends at once
    /// (`CloudTranscriptionService`: three chunks for each source).
    static let requestsPerTranscription = 6

    var body: some View {
        Section {
            placeGroup(
                title: "Your API key",
                detail: "OpenAI, Gemini, Anthropic",
                transcriptions: limitStepper(
                    \.apiTranscriptions,
                    range: ConcurrencyLimits.apiRange,
                    label: "Transcriptions with an API key",
                ),
                summaries: limitStepper(
                    \.apiSummaries,
                    range: ConcurrencyLimits.apiRange,
                    label: "Summaries with an API key",
                ),
            )
            placeGroup(
                title: "Your subscription",
                detail: "Claude, Codex, Cursor, Gemini plan. Starts a program for each job.",
                transcriptions: limitStepper(
                    \.subscriptionTranscriptions,
                    range: ConcurrencyLimits.subscriptionTranscriptionRange,
                    label: "Transcriptions with a subscription",
                ),
                summaries: limitStepper(
                    \.subscriptionSummaries,
                    range: ConcurrencyLimits.subscriptionSummaryRange,
                    label: "Summaries with a subscription",
                ),
            )
            LabeledContent {
                Text("1")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } label: {
                Text("This Mac")
                Text("WhisperKit, TinyASR, Apple Speech, Ollama. Always one, so the Mac stays fast. "
                    + "Waits while you record.")
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("How many run at once")
        } footer: {
            Text(requestsNote)
                .foregroundStyle(.secondary)
        }
    }

    private var requestsNote: String {
        let total = config.concurrency.clamped.apiTranscriptions * Self.requestsPerTranscription
        return "A long call already sends up to \(Self.requestsPerTranscription) requests to the API at once, "
            + "so this allows up to \(total) at the same time. A new API account can refuse this many "
            + "requests. Transcribeer then waits and tries again."
    }

    private func placeGroup(
        title: String,
        detail: String,
        transcriptions: some View,
        summaries: some View,
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            transcriptions
            summaries
        }
    }

    private func limitStepper(
        _ keyPath: WritableKeyPath<ConcurrencyLimits, Int>,
        range: ClosedRange<Int>,
        label: String,
    ) -> some View {
        let value = Binding(
            get: { ConcurrencyLimits.clamp(config.concurrency[keyPath: keyPath], range) },
            set: { newValue in
                config.concurrency[keyPath: keyPath] = ConcurrencyLimits.clamp(newValue, range)
                save()
            },
        )
        let shortLabel = label.hasPrefix("Transcriptions") ? "Transcriptions" : "Summaries"
        return Stepper(value: value, in: range) {
            HStack {
                Text(shortLabel)
                Spacer()
                Text("\(value.wrappedValue)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue("\(value.wrappedValue)")
    }
}
