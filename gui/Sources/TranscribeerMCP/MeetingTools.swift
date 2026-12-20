import Foundation
import TranscribeerSessions

/// What a tool returns: JSON for the client, the same JSON as text for the
/// model, or an error message the model can act on.
struct ToolOutput {
    let text: String
    let structured: JSONRPC.Object?
    let isError: Bool

    static func success(_ structured: JSONRPC.Object) -> Self {
        Self(text: JSONRPC.encodeLine(structured) ?? "{}", structured: structured, isError: false)
    }

    static func failure(_ message: String) -> Self {
        Self(text: message, structured: nil, isError: true)
    }
}

/// The three read-only tools over a `SessionStore`. Every call reads the
/// folder again, so new meetings show up without a restart.
struct MeetingTools {
    let store: SessionStore
    /// Zone for output times and for `YYYY-MM-DD` inputs.
    let timeZone: TimeZone

    /// The tool result, or `nil` when there is no tool called `name`.
    func call(_ name: String, arguments: JSONRPC.Object) -> ToolOutput? {
        let args = ToolArguments(raw: arguments)
        do {
            switch name {
            case Name.list: return .success(try listMeetings(args))
            case Name.get: return .success(try getMeeting(args))
            case Name.search: return .success(try searchMeetings(args))
            default: return nil
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - list_meetings

    private func listMeetings(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly(["from", "to", "query", "limit", "cursor"])
        let range = try args.dateRange(in: timeZone)
        let query = try args.string("query")
        let limit = try args.int("limit", default: Limits.listDefault, in: 1...Limits.listMax)
        let offset = try cursorOffset(args.string("cursor"))

        let matches = store.list().filter { record in
            range.contains(record.start)
                && (query.map { record.title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                    ?? true)
        }
        let page = matches.dropFirst(offset).prefix(limit)
        var result: JSONRPC.Object = ["meetings": page.map(summary), "total": matches.count]
        let next = offset + page.count
        if next < matches.count { result["nextCursor"] = String(next) }
        return result
    }

    private func cursorOffset(_ cursor: String?) throws -> Int {
        guard let cursor else { return 0 }
        guard let offset = Int(cursor), offset >= 0 else {
            throw ToolInputError("cursor is not valid. Pass nextCursor from the previous call, or leave it out.")
        }
        return offset
    }

    // MARK: - get_meeting

    private func getMeeting(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly(["id", "include_transcript", "transcript_offset", "transcript_max_chars"])
        guard let id = try args.string("id") else { throw ToolInputError("id is required.") }
        let includeTranscript = try args.bool("include_transcript", default: false)
        let offset = try args.int("transcript_offset", default: 0, in: 0...Int(Int32.max))
        let maxChars = try args.int(
            "transcript_max_chars",
            default: Limits.transcriptDefault,
            in: Limits.transcriptMin...Limits.transcriptMax,
        )
        let record = try store.session(id: id)

        var result = summary(record)
        result["language"] = record.language
        result["notes"] = record.notes
        result["summary"] = store.summary(of: record) ?? NSNull()
        result["participants"] = record.participants.map { participant in
            ["name": participant.name, "is_me": participant.isMe, "is_host": participant.isHost || participant.isCoHost]
        }
        if let event = calendarEvent(record) { result["calendar_event"] = event }
        if includeTranscript {
            guard let raw = store.transcript(of: record) else {
                throw ToolInputError("Meeting \(id) has no transcript yet.")
            }
            result["transcript"] = try TranscriptPage.make(
                text: TranscriptPage.clean(raw),
                offset: offset,
                maxChars: maxChars,
            )
        }
        return result
    }

    private func calendarEvent(_ record: SessionRecord) -> JSONRPC.Object? {
        guard record.calendarTitle != nil || !record.calendarAttendees.isEmpty else { return nil }
        var event: JSONRPC.Object = [:]
        event["title"] = record.calendarTitle
        event["organizer"] = record.calendarOrganizer
        event["attendees"] = record.calendarAttendees.map { attendee in
            var item: JSONRPC.Object = [:]
            item["name"] = attendee.name
            item["email"] = attendee.email
            item["status"] = attendee.status
            return item
        }
        return event
    }

    // MARK: - search_meetings

    private func searchMeetings(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly(["query", "from", "to", "limit"])
        guard let query = try args.string("query"), query.count >= Limits.queryMinLength else {
            throw ToolInputError("query must have at least \(Limits.queryMinLength) characters.")
        }
        let range = try args.dateRange(in: timeZone)
        let limit = try args.int("limit", default: Limits.searchDefault, in: 1...Limits.searchMax)

        var meetings: [JSONRPC.Object] = []
        var total = 0
        for record in store.list() where range.contains(record.start) {
            guard let found = SessionSearch.search(
                query: query,
                title: record.title,
                summary: store.summary(of: record),
                transcript: store.transcript(of: record),
                maxHits: Limits.snippetsPerMeeting,
            ) else { continue }
            total += 1
            guard meetings.count < limit else { continue }
            meetings.append([
                "id": record.id,
                "title": record.title,
                "start": timestamp(record.start),
                "match_count": found.matchCount,
                "snippets": found.hits.map(snippet),
            ])
        }
        return ["query": query, "meetings": meetings, "total_meetings": total, "truncated": total > meetings.count]
    }

    private func snippet(_ hit: SessionSearch.Hit) -> JSONRPC.Object {
        var item: JSONRPC.Object = ["source": hit.source.rawValue, "text": hit.text]
        if let start = hit.start {
            item["timestamp"] = TranscriptParser.formatTimestamp(start)
            item["start_seconds"] = Int(start)
        }
        item["speaker"] = hit.speaker
        return item
    }

    // MARK: - Shared

    /// The fields `list_meetings` returns for one meeting.
    private func summary(_ record: SessionRecord) -> JSONRPC.Object {
        var item: JSONRPC.Object = [
            "id": record.id,
            "title": record.title,
            "start": timestamp(record.start),
            "participants": record.participantNames,
            "has_transcript": record.hasTranscript,
            "has_summary": record.hasSummary,
        ]
        item["end"] = record.end.map(timestamp)
        item["duration_seconds"] = store.durationSeconds(of: record).map { Int($0.rounded()) }
        item["description"] = record.description
        return item
    }

    private func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
