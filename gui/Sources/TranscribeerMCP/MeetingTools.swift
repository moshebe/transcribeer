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

/// The `people` and `tags` filters of `list_meetings` and `search_meetings`.
/// Every entry must match: a person by part of the name, without case and
/// accents; a tag without case and spaces at the ends.
struct MeetingFilter {
    let people: [String]
    let tags: [String]

    init(_ args: ToolArguments) throws {
        people = try args.stringArray("people", maxCount: MeetingTools.Limits.filterMax)
        tags = try args.stringArray("tags", maxCount: MeetingTools.Limits.filterMax)
    }

    func matches(_ record: SessionRecord) -> Bool {
        record.matches(people: people, tags: tags)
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
            case Name.actionItems: return .success(try listActionItems(args))
            default: return nil
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - list_meetings

    private func listMeetings(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly(["from", "to", "query", "limit", "cursor", "people", "tags"])
        let range = try args.dateRange(in: timeZone)
        let query = try args.string("query")
        let filter = try MeetingFilter(args)
        let limit = try args.int("limit", default: Limits.listDefault, in: 1...Limits.listMax)
        let cursor = try Cursor(args.string("cursor"))

        var outlines: [String: SessionOutline.Loaded] = [:]
        let matches = store.list().filter { record in
            guard range.contains(record.start), filter.matches(record) else { return false }
            let outline = store.outline(of: record)
            outlines[record.id] = outline
            guard let query else { return true }
            return Self.contains(record.title, query)
                || (outline?.outline.topics.contains { Self.contains($0.title, query) } ?? false)
                || (outline?.outline.keywords.contains { Self.contains($0, query) } ?? false)
        }
        let remaining = cursor.map { cursor in matches.filter(cursor.isBefore) } ?? matches
        let page = remaining.prefix(limit)
        var result: JSONRPC.Object = [
            "meetings": page.map { summary($0, outline: outlines[$0.id]) },
            "total": matches.count,
        ]
        if remaining.count > page.count, let last = page.last {
            result["nextCursor"] = Cursor(record: last).text
        }
        return result
    }

    /// Where the next page starts: the start time and id of the last meeting
    /// sent. Keyed on the sort order, not an offset, so a meeting recorded
    /// between two calls doesn't repeat or skip one.
    struct Cursor {
        let start: TimeInterval
        let id: String

        init(record: SessionRecord) {
            start = record.start.timeIntervalSince1970
            id = record.id
        }

        /// `nil` without a cursor. Throws for text that isn't a cursor.
        init?(_ text: String?) throws {
            guard let text else { return nil }
            let parts = text.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let start = TimeInterval(parts[0]), start.isFinite, !parts[1].isEmpty else {
                throw ToolInputError("cursor is not valid. Pass nextCursor from the previous call, or leave it out.")
            }
            self.start = start
            id = parts[1]
        }

        /// `String(Double)` is the shortest text that reads back to the same
        /// value, so the cursor matches the start time exactly.
        var text: String { "\(start)|\(id)" }

        /// Whether `record` sorts after this cursor (newest first, then id
        /// descending, as `SessionStore.list()` sorts).
        func isBefore(_ record: SessionRecord) -> Bool {
            let recordStart = record.start.timeIntervalSince1970
            return recordStart == start ? record.id < id : recordStart < start
        }
    }

    // MARK: - get_meeting

    private func getMeeting(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly([
            "id", "include_transcript", "transcript_offset", "transcript_max_chars", "transcript_from", "transcript_to",
        ])
        guard let id = try args.string("id") else { throw ToolInputError("id is required.") }
        let range = try transcriptRange(args)
        let includeTranscript = try args.bool("include_transcript", default: range != nil)
        let offset = try args.int("transcript_offset", default: 0, in: 0...Int(Int32.max))
        let maxChars = try args.int(
            "transcript_max_chars",
            default: Limits.transcriptDefault,
            in: Limits.transcriptMin...Limits.transcriptMax,
        )
        if range != nil, !includeTranscript {
            throw ToolInputError(
                "transcript_from and transcript_to return the transcript: leave out include_transcript.",
            )
        }
        let record = try store.session(id: id)
        let outline = store.outline(of: record)

        var result = summary(record, outline: outline)
        result["outline"] = outline.map(outlineObject) ?? NSNull()
        result["language"] = record.language
        result["notes"] = record.notes
        result["summary"] = store.summary(of: record) ?? NSNull()
        result["participants"] = record.participants.map { participant in
            ["name": participant.name, "is_me": participant.isMe, "is_host": participant.isHost || participant.isCoHost]
        }
        if let event = calendarEvent(record) { result["calendar_event"] = event }
        if includeTranscript {
            guard let raw = store.transcript(of: record) else {
                throw ToolInputError(
                    record.hasTranscript
                        ? "The transcript of meeting \(id) can't be read (larger than 32 MB, or not UTF-8 text)."
                        : "Meeting \(id) has no transcript yet.",
                )
            }
            if let range {
                let lines = TranscriptParser.parse(raw)
                guard !lines.isEmpty else {
                    throw ToolInputError(
                        "The transcript of meeting \(id) has no timestamps. Use include_transcript with transcript_offset.",
                    )
                }
                result["transcript"] = TranscriptPage.range(
                    lines: lines,
                    from: range.from,
                    to: range.to,
                    maxChars: maxChars,
                )
            } else {
                result["transcript"] = try TranscriptPage.make(
                    text: TranscriptPage.clean(raw),
                    offset: offset,
                    maxChars: maxChars,
                )
            }
        }
        return result
    }

    /// `transcript_from` and `transcript_to` in seconds, or `nil` when both
    /// are absent. A missing `from` is the start of the recording.
    private func transcriptRange(_ args: ToolArguments) throws -> (from: Double, to: Double?)? {
        let from = try args.seconds("transcript_from")
        let to = try args.seconds("transcript_to")
        guard from != nil || to != nil else { return nil }
        if args.has("transcript_offset") {
            throw ToolInputError(
                "transcript_offset pages by characters and can't be used with transcript_from or transcript_to.",
            )
        }
        if let from, let to, from > to { throw ToolInputError("transcript_from must not be after transcript_to.") }
        return (from ?? 0, to)
    }

    private func calendarEvent(_ record: SessionRecord) -> JSONRPC.Object? {
        guard record.calendarTitle != nil || !record.calendarAttendees.isEmpty || !record.invited.isEmpty
        else { return nil }
        var event: JSONRPC.Object = [:]
        event["title"] = record.calendarTitle
        event["start"] = record.calendarStart.map(timestamp)
        event["end"] = record.calendarEnd.map(timestamp)
        event["location"] = record.calendarLocation
        event["agenda"] = record.calendarAgenda
        // Names only, with the user's edits. A guest with no name is left out here.
        event["invited"] = record.invited.compactMap(\.nameWithoutEmail)
        event["organizer"] = organizer(record)
        // An email only for a guest with no name.
        event["attendees"] = record.calendarAttendees.map { attendee in
            var item: JSONRPC.Object = [:]
            let name = attendee.name.flatMap(Self.nonBlank)
            item["name"] = name
            item["email"] = name == nil ? attendee.email : nil
            item["status"] = attendee.status
            return item
        }
        return event
    }

    /// The organizer's name when the event or a guest with the same email
    /// has one, else the email.
    private func organizer(_ record: SessionRecord) -> String? {
        guard let organizer = record.calendarOrganizer else { return nil }
        if let name = record.calendarOrganizerName.flatMap(Self.nonBlank) { return name }
        let guest = record.calendarAttendees.first { $0.email?.caseInsensitiveCompare(organizer) == .orderedSame }
        return guest?.name.flatMap(Self.nonBlank) ?? organizer
    }

    private static func nonBlank(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - list_action_items

    /// Action items from the outlines of the matching meetings: newest
    /// meeting first, then in time order (items the user added, with no
    /// time, last). `owner` matches part of the owner name, without case and
    /// accents. `status`: `open` (the default), `done` or `all`.
    private func listActionItems(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly(["from", "to", "owner", "status", "people", "tags", "limit"])
        let range = try args.dateRange(in: timeZone)
        let owner = try args.string("owner")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = try args.choice("status", from: ["open", "done", "all"], default: "open")
        let filter = try MeetingFilter(args)
        let limit = try args.int("limit", default: Limits.actionItemsDefault, in: 1...Limits.actionItemsMax)

        var items: [JSONRPC.Object] = []
        var total = 0
        var withoutOutline = 0
        for record in store.list() where range.contains(record.start) && filter.matches(record) {
            guard let loaded = store.outline(of: record) else {
                withoutOutline += 1
                continue
            }
            for item in Self.timeOrder(loaded.outline.actionItems) {
                if let owner, !owner.isEmpty, !(item.owner.map { Self.contains($0, owner) } ?? false) { continue }
                if status != "all", item.done != (status == "done") { continue }
                total += 1
                guard items.count < limit else { continue }
                var entry = Self.actionItem(item)
                entry["meeting_id"] = record.id
                entry["meeting_title"] = record.title
                entry["meeting_start"] = timestamp(record.start)
                if loaded.isStale { entry["stale"] = true }
                items.append(entry)
            }
        }
        return [
            "action_items": items,
            "total": total,
            "truncated": total > items.count,
            "meetings_without_outline": withoutOutline,
        ]
    }

    // MARK: - search_meetings

    private func searchMeetings(_ args: ToolArguments) throws -> JSONRPC.Object {
        try args.allowOnly(["query", "from", "to", "limit", "match", "people", "tags"])
        guard let query = try args.string("query"), query.count >= Limits.queryMinLength else {
            throw ToolInputError("query must have at least \(Limits.queryMinLength) characters.")
        }
        let range = try args.dateRange(in: timeZone)
        let limit = try args.int("limit", default: Limits.searchDefault, in: 1...Limits.searchMax)
        let match = try args.choice("match", from: ["phrase", "all", "any"], default: "phrase")
        let filter = try MeetingFilter(args)
        let records = store.list().filter { range.contains($0.start) && filter.matches($0) }
        if let mode = SessionSearch.WordMode(rawValue: match) {
            return try searchWords(query: query, mode: mode, records: records, limit: limit)
        }

        var meetings: [JSONRPC.Object] = []
        var total = 0
        for record in records {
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
                "tags": record.tags.tags,
                "people": Self.people(record),
                "match_count": found.matchCount,
                "snippets": found.hits.map(snippet),
            ])
        }
        return ["query": query, "meetings": meetings, "total_meetings": total, "truncated": total > meetings.count]
    }

    /// `match: all` and `match: any`. With `all`, meetings with more of the
    /// words in one line come first; with `any`, meetings with more of the
    /// words, then more in one line. Newest first after that.
    private func searchWords(
        query: String,
        mode: SessionSearch.WordMode,
        records: [SessionRecord],
        limit: Int,
    ) throws -> JSONRPC.Object {
        let wordQuery = SessionSearch.WordQuery(query, mode: mode)
        let words = wordQuery.words
        guard !words.isEmpty else {
            throw ToolInputError("query has no word of \(SessionSearch.minWordLength) or more letters.")
        }
        guard words.count <= Limits.queryMaxWords else {
            throw ToolInputError("query has more than \(Limits.queryMaxWords) words. Use fewer, more specific words.")
        }
        var found: [(record: SessionRecord, result: SessionSearch.WordResult)] = []
        for record in records {
            guard let result = SessionSearch.search(
                wordQuery,
                title: record.title,
                summary: store.summary(of: record),
                transcript: store.transcript(of: record),
                maxHits: Limits.snippetsPerMeeting,
            ) else { continue }
            found.append((record, result))
        }
        let ranked = found.enumerated().sorted { lhs, rhs in
            let left = rank(lhs.element.result, mode: mode)
            let right = rank(rhs.element.result, mode: mode)
            return left == right ? lhs.offset < rhs.offset : left.lexicographicallyPrecedes(right, by: >)
        }
        let meetings: [JSONRPC.Object] = ranked.prefix(limit).map { item in
            let (record, result) = item.element
            return [
                "id": record.id,
                "title": record.title,
                "start": timestamp(record.start),
                "tags": record.tags.tags,
                "people": Self.people(record),
                "match_count": result.matchCount,
                "matched_words": result.matchedWords,
                "snippets": result.hits.map(snippet),
            ]
        }
        return [
            "query": query,
            "match": mode.rawValue,
            "words": words.map(\.text),
            "meetings": meetings,
            "total_meetings": found.count,
            "truncated": found.count > meetings.count,
        ]
    }

    private func rank(_ result: SessionSearch.WordResult, mode: SessionSearch.WordMode) -> [Int] {
        switch mode {
        case .all: [result.mostWordsInOneLine]
        case .any: [result.matchedWords.count, result.mostWordsInOneLine]
        }
    }

    private func snippet(_ hit: SessionSearch.Hit) -> JSONRPC.Object {
        var item: JSONRPC.Object = ["source": hit.source.rawValue, "text": hit.text]
        if let start = hit.start {
            item["timestamp"] = TranscriptParser.formatTimestamp(start)
            item["start_seconds"] = Self.wholeSeconds(start)
        }
        item["speaker"] = hit.speaker
        return item
    }

    // MARK: - Shared

    /// The fields `list_meetings` returns for one meeting. `outline` is
    /// `fresh`, `stale` or `missing`; `topics` are the outline's titles.
    private func summary(_ record: SessionRecord, outline: SessionOutline.Loaded?) -> JSONRPC.Object {
        var item: JSONRPC.Object = [
            "id": record.id,
            "title": record.title,
            "start": timestamp(record.start),
            "participants": record.participantNames,
            "people": Self.people(record),
            "tags": record.tags.tags,
            "has_transcript": record.hasTranscript,
            "has_summary": record.hasSummary,
        ]
        item["end"] = record.end.map(timestamp)
        item["duration_seconds"] = store.durationSeconds(of: record).flatMap(Self.wholeSeconds)
        item["description"] = record.description
        item["outline"] = (outline?.status ?? .missing).rawValue
        if let outline { item["topics"] = outline.outline.topics.map(\.title) }
        return item
    }

    /// `outline` of `get_meeting`: topics, decisions and action items with
    /// their times (none for an item the user added), `done` on each action
    /// item, keywords, and `edited_at` when the user changed it. `stale: true`
    /// when the transcript changed after the outline was made. Tag suggestions are for the user and
    /// stay in the app.
    private func outlineObject(_ loaded: SessionOutline.Loaded) -> JSONRPC.Object {
        let outline = loaded.outline
        var item: JSONRPC.Object = [
            "topics": outline.topics.map { topic in
                var entry = Self.timed(["title": topic.title], topic.startSeconds)
                entry["end_seconds"] = topic.endSeconds
                entry["summary"] = topic.summary
                return entry
            },
            "decisions": outline.decisions.map { Self.timed(["text": $0.text], $0.startSeconds) },
            "action_items": outline.actionItems.map(Self.actionItem),
            "keywords": outline.keywords,
            "created_at": timestamp(outline.createdAt),
        ]
        item["edited_at"] = outline.editedAt.map(timestamp)
        if loaded.isStale { item["stale"] = true }
        return item
    }

    static func actionItem(_ item: SessionOutline.ActionItem) -> JSONRPC.Object {
        var entry = timed(["text": item.text, "done": item.done], item.startSeconds)
        entry["owner"] = item.owner
        entry["due"] = item.due
        return entry
    }

    /// Action items by start time, stable; items with no time last.
    static func timeOrder(_ items: [SessionOutline.ActionItem]) -> [SessionOutline.ActionItem] {
        items.enumerated().sorted { lhs, rhs in
            let left = lhs.element.startSeconds ?? .max
            let right = rhs.element.startSeconds ?? .max
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
    }

    /// Adds `start_seconds` and its `MM:SS` form. An item the user added
    /// has no time: it gets neither key.
    private static func timed(_ item: JSONRPC.Object, _ seconds: Int?) -> JSONRPC.Object {
        guard let seconds else { return item }
        var entry = item
        entry["start_seconds"] = seconds
        entry["timestamp"] = TranscriptParser.formatTimestamp(Double(seconds))
        return entry
    }

    /// `text` contains `query`, without case and accents.
    static func contains(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// `people` of a meeting: name, `from` (`seen`, `invited`, `added`) and
    /// `me` for the user. An email only for a guest with no name.
    static func people(_ record: SessionRecord) -> [JSONRPC.Object] {
        record.meetingPeople.map(\.jsonObject)
    }

    /// Rounded seconds, or `nil` for a value that isn't a valid time span.
    /// `Int(_:)` traps on non-finite or huge values read from a damaged file.
    static func wholeSeconds(_ seconds: Double) -> Int? {
        SessionFiles.validSeconds(seconds).map { Int($0.rounded()) }
    }

    private func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
