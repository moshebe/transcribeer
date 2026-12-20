import Foundation

/// A tool input problem the model can fix. Sent back as a tool result with
/// `isError: true`, not as a protocol error, so the model sees it.
struct ToolInputError: LocalizedError, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Typed reads of `tools/call` arguments, with messages written for the model.
struct ToolArguments {
    let raw: JSONRPC.Object

    /// Rejects names the tool doesn't know, so a typo doesn't pass silently.
    func allowOnly(_ names: Set<String>) throws {
        let unknown = Set(raw.keys).subtracting(names).sorted()
        guard unknown.isEmpty else {
            throw ToolInputError(
                "Unknown argument(s): \(unknown.joined(separator: ", ")). "
                    + "Allowed: \(names.sorted().joined(separator: ", ")).",
            )
        }
    }

    /// A trimmed, non-empty string, or `nil` when absent or blank.
    func string(_ name: String) throws -> String? {
        guard let value = raw[name], !(value is NSNull) else { return nil }
        guard let string = value as? String else { throw ToolInputError("\(name) must be a string.") }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func bool(_ name: String, default fallback: Bool) throws -> Bool {
        guard let value = raw[name], !(value is NSNull) else { return fallback }
        guard JSONRPC.isBool(value), let bool = value as? Bool else {
            throw ToolInputError("\(name) must be true or false.")
        }
        return bool
    }

    func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let value = raw[name], !(value is NSNull) else { return fallback }
        guard !JSONRPC.isBool(value), let number = value as? NSNumber,
              number.doubleValue.rounded() == number.doubleValue,
              number.doubleValue >= Double(range.lowerBound), number.doubleValue <= Double(range.upperBound)
        else {
            throw ToolInputError("\(name) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number.intValue
    }

    /// `from`/`to` as a range of start times. A `to` date (`YYYY-MM-DD`)
    /// includes that whole day.
    func dateRange(in timeZone: TimeZone) throws -> DateFilter {
        let lower = try date("from", in: timeZone, endOfDay: false)
        let upper = try date("to", in: timeZone, endOfDay: true)
        if let lower, let upper, lower >= upper {
            throw ToolInputError("from must be before to.")
        }
        return DateFilter(from: lower, until: upper)
    }

    /// A day (`YYYY-MM-DD`, local) or an ISO 8601 date-time. With
    /// `endOfDay`, a day gives the start of the next day and a date-time
    /// gives a moment just after it, so `until` is exclusive either way.
    private func date(_ name: String, in timeZone: TimeZone, endOfDay: Bool) throws -> Date? {
        guard let text = try string(name) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let day = Self.dayFormatter(timeZone).date(from: text) {
            return endOfDay ? calendar.date(byAdding: .day, value: 1, to: day) : day
        }
        let variants: [ISO8601DateFormatter.Options] = [
            .withInternetDateTime,
            [.withInternetDateTime, .withFractionalSeconds],
        ]
        for options in variants {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: text) {
                return endOfDay ? date.addingTimeInterval(0.001) : date
            }
        }
        throw ToolInputError(
            "\(name) must be a date like 2026-11-02 or a date-time like 2026-11-02T14:30:00+02:00.",
        )
    }

    private static func dayFormatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }
}

/// Start times from `from` (inclusive) up to `until` (exclusive).
struct DateFilter: Equatable {
    var from: Date?
    var until: Date?

    func contains(_ date: Date) -> Bool {
        if let from, date < from { return false }
        if let until, date >= until { return false }
        return true
    }
}
