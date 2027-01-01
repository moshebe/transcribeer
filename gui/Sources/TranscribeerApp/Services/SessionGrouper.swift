import Foundation

/// A bucket of sessions sharing a date-range label (e.g. "Today", "October",
/// "2024"). The sidebar renders one `Section` per group in the order these
/// are returned.
struct SessionGroup: Equatable {
    let title: String
    let sessions: [Session]
}

/// Groups sessions into sidebar date buckets:
/// Today → Yesterday → weekday names for the rest of the last 7 days →
/// one section per month ("June") within the current year → "Month YYYY"
/// for prior years. Empty buckets are omitted.
///
/// Pure, injectable `now` + calendar so tests can pin the reference date
/// without relying on the system clock.
enum SessionGrouper {
    static func group(
        _ sessions: [Session],
        now: Date,
        calendar: Calendar = .current,
    ) -> [SessionGroup] {
        guard !sessions.isEmpty else { return [] }

        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: today),
              let startOfYear = calendar.date(
                from: calendar.dateComponents([.year], from: today),
              )
        else { return [SessionGroup(title: "All", sessions: sessions)] }

        // Preserve sort order of the input (sessions arrive newest-first
        // from `SessionManager.listSessions`).
        var buckets: [(key: String, title: String, sessions: [Session])] = []
        var index: [String: Int] = [:]
        let weekdayFormatter = cachedFormatter("EEEE", calendar: calendar)
        let monthFormatter = cachedFormatter("LLLL", calendar: calendar)
        let monthYearFormatter = cachedFormatter("LLLL yyyy", calendar: calendar)

        // Sessions come newest first, so most share the bucket of the one
        // before. `last.range` skips the calendar math for those.
        var last: (range: Range<Date>, key: String)?
        for session in sessions {
            let key: String
            if let last, last.range.contains(session.date) {
                key = last.key
            } else {
                let sessionDay = calendar.startOfDay(for: session.date)
                let found = bucket(
                    sessionDay: sessionDay,
                    sessionDate: session.date,
                    today: today,
                    yesterday: yesterday,
                    sevenDaysAgo: sevenDaysAgo,
                    startOfYear: startOfYear,
                    calendar: calendar,
                    weekdayFormatter: weekdayFormatter,
                    monthFormatter: monthFormatter,
                    monthYearFormatter: monthYearFormatter,
                )
                key = found.key
                last = found.range.map { ($0, found.key) }
                if index[key] == nil {
                    index[key] = buckets.count
                    buckets.append((key: key, title: found.title, sessions: []))
                }
            }
            if let existing = index[key] { buckets[existing].sessions.append(session) }
        }

        return buckets.map { SessionGroup(title: $0.title, sessions: $0.sessions) }
    }

    // The bucket of one session, and the dates that fall in the same bucket
    // (`nil` when the calendar can't say).
    // swiftlint:disable:next function_parameter_count
    private static func bucket(
        sessionDay: Date,
        sessionDate: Date,
        today: Date,
        yesterday: Date,
        sevenDaysAgo: Date,
        startOfYear: Date,
        calendar: Calendar,
        weekdayFormatter: DateFormatter,
        monthFormatter: DateFormatter,
        monthYearFormatter: DateFormatter,
    ) -> (key: String, title: String, range: Range<Date>?) {
        if sessionDay >= today { return ("today", "Today", today..<Date.distantFuture) }
        if sessionDay >= yesterday { return ("yesterday", "Yesterday", yesterday..<today) }
        if sessionDay >= sevenDaysAgo {
            // Within the trailing 7 days → one section per weekday. Key by
            // the absolute day so two "Monday"s from different weeks never
            // collide (in practice the 7-day window can’t include two of
            // the same weekday, but the key stays correct regardless).
            let dayKey = Int(sessionDay.timeIntervalSince1970)
            let nextDay = calendar.date(byAdding: .day, value: 1, to: sessionDay)
            return ("day-\(dayKey)", weekdayFormatter.string(from: sessionDate), nextDay.flatMap { span(sessionDay, $0) })
        }
        let month = calendar.dateInterval(of: .month, for: sessionDate)
        if sessionDay >= startOfYear {
            // Same calendar year, older than the 7-day window → one bucket
            // per month ("June", "May", ...).
            let monthNumber = calendar.component(.month, from: sessionDate)
            let range = month.flatMap { span(max($0.start, startOfYear), min($0.end, sevenDaysAgo)) }
            return ("m-\(monthNumber)", monthFormatter.string(from: sessionDate), range)
        }
        // Prior year: one bucket per "Month YYYY" so a long history doesn’t
        // collapse into a single "2023" lump.
        let comps = calendar.dateComponents([.year, .month], from: sessionDate)
        let year = comps.year ?? 0
        let monthNumber = comps.month ?? 0
        let range = month.flatMap { span($0.start, min($0.end, startOfYear)) }
        return ("y-\(year)-m-\(monthNumber)", monthYearFormatter.string(from: sessionDate), range)
    }

    /// `lower..<upper`, or `nil` when it would be empty (never traps).
    private static func span(_ lower: Date, _ upper: Date) -> Range<Date>? {
        lower < upper ? lower..<upper : nil
    }

    private static func cachedFormatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let fmt = DateFormatter()
        fmt.calendar = calendar
        // Same zone as the bucket math, so a title never names the next month.
        fmt.timeZone = calendar.timeZone
        fmt.locale = calendar.locale ?? .current
        fmt.setLocalizedDateFormatFromTemplate(format)
        return fmt
    }
}
