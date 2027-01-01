import Charts
import SwiftUI

// MARK: - This month

/// Four numbers of a month: meetings, hours, estimated cost, free hours.
struct UsageStatsRow: View {
    let month: UsageMonthTotal
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            UsageStat(title: "Meetings", value: UsageFormat.count(month.meetings, locale: locale))
            UsageStat(title: "Hours transcribed", value: UsageFormat.hours(month.transcribedSeconds, locale: locale))
            UsageStat(
                title: "Estimated cost",
                value: month.hasPaidRuns ? "≈ " + UsageFormat.cost(month.estimatedCost, locale: locale) : "None",
                accessibilityValue: month.hasPaidRuns
                    ? "about " + UsageFormat.cost(month.estimatedCost, locale: locale) : "No paid runs",
            )
            UsageStat(
                title: "Free on this Mac",
                value: UsageFormat.hours(month.transcribedSeconds(.local), locale: locale),
            )
        }
        .padding(.vertical, 4)
    }
}

private struct UsageStat: View {
    let title: String
    let value: String
    var accessibilityValue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue ?? value)
    }
}

/// One service in a month: runs and hours or tokens, and its cost, or
/// "Subscription", or "Free on this Mac".
struct UsageServiceRow: View {
    let total: UsageTotal
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(total.serviceName)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(price)
                    .monospacedDigit()
                    .foregroundStyle(total.billing == .apiKey ? .primary : .secondary)
                if total.billing == .apiKey, total.unpricedRuns > 0, total.unpricedRuns < total.runs {
                    Text(unpricedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = [
            stageName,
            total.runs == 1 ? "1 run" : "\(UsageFormat.count(total.runs, locale: locale)) runs",
        ]
        if total.stage == .transcription {
            parts.append(UsageFormat.hours(total.audioSeconds, locale: locale))
        } else if total.inputTokens + total.outputTokens > 0 {
            parts.append("\(UsageFormat.count(total.inputTokens + total.outputTokens, locale: locale)) tokens")
        }
        return parts.joined(separator: " · ")
    }

    private var stageName: String {
        switch total.stage {
        case .transcription: "Transcription"
        case .summary: "Summary"
        case .outline: "Outline"
        case .profile: "Profile writing"
        }
    }

    private var price: String {
        switch total.billing {
        case .apiKey:
            total.unpricedRuns == total.runs ? "No price" : "≈ " + UsageFormat.cost(total.estimatedCost, locale: locale)
        case .subscription: "Subscription"
        case .local: "Free on this Mac"
        }
    }

    private var unpricedText: String {
        total.unpricedRuns == 1 ? "1 run has no price" : "\(total.unpricedRuns) runs have no price"
    }
}

// MARK: - Last 12 months

/// One month in the list under the chart.
struct UsageMonthRow: View {
    let month: UsageMonthTotal
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(UsageFormat.month(month.month, locale: locale))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(month.hasPaidRuns ? "≈ " + UsageFormat.cost(month.estimatedCost, locale: locale) : "No paid runs")
                .monospacedDigit()
                .foregroundStyle(month.hasPaidRuns ? .primary : .secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        let meetings = month.meetings == 1 ? "1 meeting" : "\(UsageFormat.count(month.meetings, locale: locale)) meetings"
        return "\(meetings) · \(UsageFormat.hours(month.transcribedSeconds, locale: locale)) transcribed"
    }
}

/// Hours transcribed in each month, by how they were paid for.
struct UsageHoursChart: View {
    let months: [UsageMonthTotal]
    @Environment(\.locale) private var locale

    private struct Bar: Identifiable {
        let month: UsageMonth
        let billing: UsageBilling
        let hours: Double
        var id: String { "\(month)-\(billing.rawValue)" }
    }

    private var bars: [Bar] {
        months.flatMap { month in
            UsageBilling.allCases.map { billing in
                Bar(month: month.month, billing: billing, hours: month.transcribedSeconds(billing) / 3600)
            }
        }
    }

    var body: some View {
        Chart(bars) { bar in
            BarMark(
                x: .value("Month", bar.month.firstDay(), unit: .month),
                y: .value("Hours", bar.hours),
            )
            .foregroundStyle(by: .value("Paid with", Self.label(bar.billing)))
            .accessibilityLabel(UsageFormat.month(bar.month, locale: locale))
            .accessibilityValue("\(Self.label(bar.billing)): \(UsageFormat.hours(bar.hours * 3600, locale: locale))")
        }
        .chartForegroundStyleScale([
            Self.label(.apiKey): Color.accentColor,
            Self.label(.subscription): Color.purple,
            Self.label(.local): Color.green,
        ])
        .chartXAxis {
            AxisMarks(values: .stride(by: .month)) { _ in
                AxisValueLabel(format: .dateTime.month(.narrow).locale(locale), centered: true)
            }
        }
        .chartYAxisLabel("Hours")
        .chartLegend(position: .bottom, alignment: .leading)
        .accessibilityLabel("Hours transcribed in the last 12 months")
    }

    static func label(_ billing: UsageBilling) -> String {
        switch billing {
        case .apiKey: "API key"
        case .subscription: "Subscription"
        case .local: "This Mac"
        }
    }
}

// MARK: - Limit

/// How much of the monthly limit the month used.
struct UsageLimitMeter: View {
    let spent: Double
    let limit: Double
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: min(spent, limit), total: max(limit, 0.01))
                .tint(spent >= limit ? .orange : .accentColor)
            Text("≈ \(UsageFormat.cost(spent, locale: locale)) of \(UsageFormat.cost(limit, locale: locale)) this month")
                .font(.callout)
                .foregroundStyle(spent >= limit ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Used of the monthly limit")
        .accessibilityValue("about \(UsageFormat.cost(spent, locale: locale)) of \(UsageFormat.cost(limit, locale: locale))")
    }
}
