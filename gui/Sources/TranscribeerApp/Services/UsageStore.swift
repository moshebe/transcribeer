import Foundation

/// Reads and writes usage for the app: the running record and the session
/// folders. Reading is done off the main thread.
enum UsageStore {
    /// The Usage report for `sessionsDir`, built on a background thread.
    static func report(
        sessionsDir: String,
        ledger: UsageLedger = .shared,
        scanner: SessionUsageScanner = .shared,
        now: Date = Date(),
    ) async -> UsageReport {
        await Task.detached(priority: .utility) {
            UsageReport.build(
                ledger: ledger.read(),
                sessions: scanner.records(sessionsDir: sessionsDir),
                now: now,
            )
        }.value
    }

    /// Add a finished run to the running record.
    static func record(
        _ usage: PipelineUsage,
        stage: UsageRecord.Stage,
        isNewMeeting: Bool,
        ledger: UsageLedger = .shared,
    ) {
        ledger.append(UsageRecord(usage, stage: stage, isNewMeeting: isNewMeeting))
    }
}

/// Number formats of the Usage page. They follow the system language and region.
enum UsageFormat {
    /// An estimated cost in US dollars, with cents; below one cent, "< $0.01".
    static func cost(_ value: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: locale)
        if value > 0, value < 0.01 {
            return "< " + 0.01.formatted(style.precision(.fractionLength(2)))
        }
        return value.formatted(style.precision(.fractionLength(2)))
    }

    /// Hours with one decimal: "12.5 h".
    static func hours(_ seconds: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let measurement = Measurement(value: seconds / 3600, unit: UnitDuration.hours)
        return measurement.formatted(.measurement(
            width: .abbreviated,
            usage: .asProvided,
            numberFormatStyle: .number.precision(.fractionLength(0...1)).locale(locale),
        ).locale(locale))
    }

    static func count(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        value.formatted(.number.locale(locale))
    }

    /// Month and year in the system calendar: "January 2027".
    static func month(_ month: UsageMonth, locale: Locale = .autoupdatingCurrent) -> String {
        month.firstDay().formatted(.dateTime.month(.wide).year().locale(locale))
    }

    /// Short month for the chart axis: "Jan".
    static func shortMonth(_ month: UsageMonth, locale: Locale = .autoupdatingCurrent) -> String {
        month.firstDay().formatted(.dateTime.month(.abbreviated).locale(locale))
    }

    static func day(_ date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        date.formatted(.dateTime.day().month(.wide).year().locale(locale))
    }
}
