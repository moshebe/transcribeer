import Foundation
import Testing
@testable import TranscribeerApp

/// `SessionGrouper` reuses the last bucket while dates stay in its range. The
/// result must be the same as when each session is put in a bucket alone.
struct SessionGrouperRangeTests {
    @Test(arguments: ["UTC", "America/New_York", "Asia/Jerusalem", "Australia/Lord_Howe"])
    func sameBucketsAsOneByOne(zone: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 30, hour: 9)))
        // Every 5 hours back over two years: crosses days, months, years and
        // clock changes. Plus one session in the future.
        let dates = [now.addingTimeInterval(3600)] + (0..<3500).map { now.addingTimeInterval(Double(-$0) * 5 * 3600) }
        let sessions = dates.enumerated().map { Self.session(id: "s\($0.offset)", date: $0.element) }

        let grouped = SessionGrouper.group(sessions, now: now, calendar: calendar)
        var titles: [String: String] = [:]
        for group in grouped { for session in group.sessions { titles[session.id] = group.title } }
        for session in sessions {
            let alone = SessionGrouper.group([session], now: now, calendar: calendar).first?.title
            #expect(titles[session.id] == alone, "\(session.date)")
        }
        #expect(grouped.flatMap(\.sessions).count == sessions.count)
    }

    @Test func unsortedInputKeepsOneGroupPerTitle() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let old = Self.session(id: "old", date: now.addingTimeInterval(-400 * 86_400))
        let today = Self.session(id: "today", date: now)
        let groups = SessionGrouper.group([old, today, old], now: now, calendar: calendar)
        #expect(groups.map(\.sessions.count) == [2, 1])
    }

    private static func session(id: String, date: Date) -> Session {
        Session(
            id: id,
            path: URL(fileURLWithPath: "/tmp/\(id)"),
            name: id,
            isUntitled: false,
            date: date,
            formattedDate: "",
            duration: "",
            snippet: "",
            language: nil,
            detectedLanguage: nil,
            hasAudio: false,
            hasTranscript: false,
            hasSummary: false,
            startedAt: nil,
            endedAt: nil,
        )
    }
}
