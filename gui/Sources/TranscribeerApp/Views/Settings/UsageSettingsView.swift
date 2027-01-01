import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings page: what the runs of this month and the last 12 months add up
/// to, the optional monthly limit, and the CSV export.
///
/// A cost is always an estimate from the price list at run time and shows as
/// "≈". Audio hours and token counts are exact. A subscription shows runs and
/// hours, never a price.
struct UsageSettingsView: View {
    @Binding var config: AppConfig
    let save: () -> Void
    /// Set by the picture tests: the page shows it and reads nothing.
    var fixedReport: UsageReport?

    @State private var loaded: UsageReport?
    @State private var exportError: String?
    @Environment(\.locale) private var locale

    private var report: UsageReport? { fixedReport ?? loaded }

    var body: some View {
        Form {
            if let report {
                if report.isEmpty {
                    emptySection
                } else {
                    thisMonthSection(report.current)
                    yearSection(report)
                }
                UsageLimitSection(config: $config, save: save, spent: report.current.estimatedCost)
                if !report.isEmpty {
                    aboutSection(report)
                }
            } else {
                Section {
                    ProgressView("Adding up usage…")
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .settingsForm()
        .task(id: config.sessionsDir) {
            guard fixedReport == nil else { return }
            loaded = await UsageStore.report(sessionsDir: config.sessionsDir)
        }
        .alert("The CSV file was not saved", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } },
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    // MARK: - Sections

    private var emptySection: some View {
        Section {
            PanelMessage(
                title: "No usage yet",
                detail: "When a meeting is transcribed or summarized, its hours, runs and estimated cost show here.",
            ) { EmptyView() }
                .frame(minHeight: 160)
        }
    }

    private func thisMonthSection(_ month: UsageMonthTotal) -> some View {
        Section {
            UsageStatsRow(month: month)
            if month.services.isEmpty {
                Text("No transcripts or summaries this month yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(month.services) { UsageServiceRow(total: $0) }
            }
        } header: {
            Text("This month: \(UsageFormat.month(month.month, locale: locale))")
        }
    }

    private func yearSection(_ report: UsageReport) -> some View {
        Section {
            UsageHoursChart(months: report.months)
                .frame(height: 160)
                .padding(.vertical, 4)
            ForEach(report.months.reversed().filter { !$0.isEmpty }) { UsageMonthRow(month: $0) }
        } header: {
            HStack {
                Text("Last 12 months")
                Spacer()
                Button("Export CSV…") { export(report) }
                    .controlSize(.small)
                    .accessibilityHint("Saves one row for each month, service and model.")
            }
        }
    }

    private func aboutSection(_ report: UsageReport) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Costs are estimates from the public price of the model at the time of the run. "
                    + "Your bill can be different. Audio hours and token counts are exact.")
                Text(completeText(report))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("About these numbers")
        }
    }

    private func completeText(_ report: UsageReport) -> String {
        guard let start = report.completeFrom else {
            return "Only the last run and the run before it count for each meeting."
        }
        return "Complete from \(UsageFormat.day(start, locale: locale)). Before that date, only the last run "
            + "and the run before it count for each meeting, and deleted meetings are missing."
    }

    // MARK: - Export

    private func export(_ report: UsageReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Transcribeer usage \(report.current.month).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.csv().utf8).write(to: url, options: .atomic)
        } catch {
            exportError = error.localizedDescription
        }
    }
}

// MARK: - Monthly limit

/// The optional monthly limit: a switch, the amount, and how much of it the
/// month used.
struct UsageLimitSection: View {
    @Binding var config: AppConfig
    let save: () -> Void
    let spent: Double
    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            Toggle("Ask before a paid run when the month is over a limit", isOn: Binding(
                get: { config.usage.monthlyLimitEnabled },
                set: { config.usage.monthlyLimitEnabled = $0; save() },
            ))
            LabeledContent("Monthly limit") {
                TextField(
                    "Monthly limit",
                    value: Binding(
                        get: { config.usage.monthlyLimitUSD },
                        set: { value in
                            let range = AppConfig.UsageSettings.limitRange
                            config.usage.monthlyLimitUSD = min(max(value, range.lowerBound), range.upperBound)
                            save()
                        },
                    ),
                    format: .currency(code: "USD").locale(locale),
                )
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 120)
            }
            .disabled(!config.usage.monthlyLimitEnabled)
            if config.usage.monthlyLimitEnabled {
                UsageLimitMeter(spent: spent, limit: config.usage.monthlyLimitUSD)
            }
        } header: {
            Text("Monthly limit")
        } footer: {
            Text("Paid runs use an API key. When the estimated cost of the month passes the limit, Transcribeer "
                + "tells you and asks before the next paid run. A recording never stops, and work on this Mac "
                + "and with a subscription never waits.")
                .foregroundStyle(.secondary)
        }
    }
}
