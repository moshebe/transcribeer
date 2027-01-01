import Foundation

/// The `tools/list` entries. The model reads these descriptions to decide
/// what to call, so they say what each tool returns and what it costs.
extension MeetingTools {
    enum Name {
        static let list = "list_meetings"
        static let get = "get_meeting"
        static let search = "search_meetings"
        static let actionItems = "list_action_items"
    }

    enum Limits {
        static let listDefault = 20
        static let listMax = 100
        static let searchDefault = 10
        static let searchMax = 50
        static let snippetsPerMeeting = 3
        static let transcriptDefault = 20_000
        static let transcriptMin = 1_000
        static let transcriptMax = 100_000
        static let queryMinLength = 2
        static let queryMaxWords = 20
        static let filterMax = 10
        static let actionItemsDefault = 50
        static let actionItemsMax = 200
    }

    /// In a fixed order, so clients can cache the list.
    static let definitions: [JSONRPC.Object] = [listMeetings, getMeeting, searchMeetings, listActionItems]

    private static let readOnly: JSONRPC.Object = [
        "readOnlyHint": true,
        "destructiveHint": false,
        "idempotentHint": true,
        "openWorldHint": false,
    ]

    private static let fromProperty: JSONRPC.Object = [
        "type": "string",
        "description": "Earliest meeting start. A local day (2026-11-02) or an ISO 8601 date-time.",
    ]

    private static let toProperty: JSONRPC.Object = [
        "type": "string",
        "description": "Latest meeting start. A local day (2026-11-02) includes that whole day; "
            + "an ISO 8601 date-time is inclusive.",
    ]

    private static let peopleProperty: JSONRPC.Object = [
        "type": "array",
        "items": ["type": "string", "minLength": 1],
        "maxItems": Limits.filterMax,
        "description": "Only meetings with every one of these people. A person matches by part of the name, "
            + "without case and accents (\"dana\" finds \"Dana Levi\"). Seen, invited and added people all count.",
    ]

    private static let tagsProperty: JSONRPC.Object = [
        "type": "array",
        "items": ["type": "string", "minLength": 1],
        "maxItems": Limits.filterMax,
        "description": "Only meetings with every one of these tags (\"1:1\", \"Interview\", or the user's own). "
            + "Case doesn't matter.",
    ]

    private static let listMeetings: JSONRPC.Object = [
        "name": Name.list,
        "title": "List meetings",
        "description": """
        List the user's recorded meetings, newest first. Filter by start date, by text in the title, the \
        outline topics or the keywords, by people and by tags. Each meeting has: id, title, start and end \
        (local time, ISO 8601), duration_seconds, participants (names seen in the call, else the calendar \
        invitees), people, tags, a one-line description when one exists, has_transcript / has_summary, \
        outline (fresh, stale or missing) and, with an outline, its topics. Each entry of people has \
        name and from: seen (in the call), invited (on the calendar invitation only: it does not mean the \
        person joined) or added (by the user); the user has me: true. A name is an email only when the \
        invitation has no name. Fields that are unknown are left out. Returns at most `limit` meetings; \
        when there are more, pass `nextCursor` back as `cursor` for the next page.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "from": fromProperty,
                "to": toProperty,
                "query": [
                    "type": "string",
                    "description": "Case-insensitive text to find in the title, the outline topics or the keywords.",
                ],
                "people": peopleProperty,
                "tags": tagsProperty,
                "limit": [
                    "type": "integer",
                    "minimum": 1,
                    "maximum": Limits.listMax,
                    "default": Limits.listDefault,
                    "description": "Most meetings to return.",
                ],
                "cursor": [
                    "type": "string",
                    "description": "nextCursor from the previous list_meetings call with the same filters.",
                ],
            ] as JSONRPC.Object,
            "additionalProperties": false,
        ] as JSONRPC.Object,
        "annotations": readOnly,
    ]

    private static let getMeeting: JSONRPC.Object = [
        "name": Name.get,
        "title": "Get a meeting",
        "description": """
        Get one meeting by id: its details, participants, calendar event (title, start, end, invited names \
        as the user edited them, organizer, location and the agenda from the invitation, which other people \
        wrote), the user's notes and the summary \
        (Markdown, null when there is none), and the outline (null when there is none): topics, decisions \
        and action_items, each with start_seconds and timestamp, and keywords. An item the user added by \
        hand has no start_seconds or timestamp. Each action item has done: true when the user checked it \
        off. edited_at is set when the user changed the outline. An outline with stale: true \
        was made from an older transcript, so check the transcript. \
        The transcript is left out unless include_transcript is true. \
        The transcript comes in pages of transcript_max_chars characters, one line per turn as \
        "[MM:SS] Speaker: text"; when transcript.next_offset is not null, call again with \
        transcript_offset set to it to read on. To read only part of the meeting, pass transcript_from and \
        transcript_to (seconds from the recording start, or MM:SS; a start_seconds from search_meetings \
        or from the outline fits): you get the lines that overlap that time, and no include_transcript is needed. Then \
        transcript has text, returned_lines, total_lines and next_from_seconds; when next_from_seconds is \
        not null, pass it as transcript_from to read on. Read the outline and the summary first and fetch \
        the transcript only when you need the exact words.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "Meeting id from list_meetings or search_meetings."],
                "include_transcript": [
                    "type": "boolean",
                    "default": false,
                    "description": "Include a page of the transcript.",
                ],
                "transcript_offset": [
                    "type": "integer",
                    "minimum": 0,
                    "default": 0,
                    "description": "Character where the transcript page starts. "
                        + "Not with transcript_from or transcript_to.",
                ],
                "transcript_from": [
                    "type": ["number", "string"],
                    "description": "Start of the part to read: seconds from the recording start (6005), "
                        + "or MM:SS or HH:MM:SS (\"100:05\"). Minutes can pass 99. Default: the start.",
                ],
                "transcript_to": [
                    "type": ["number", "string"],
                    "description": "End of the part to read, in the same form, inclusive. Default: the end.",
                ],
                "transcript_max_chars": [
                    "type": "integer",
                    "minimum": Limits.transcriptMin,
                    "maximum": Limits.transcriptMax,
                    "default": Limits.transcriptDefault,
                    "description": "Most transcript characters to return. "
                        + "With transcript_from, the page ends after a full line.",
                ],
            ] as JSONRPC.Object,
            "required": ["id"],
            "additionalProperties": false,
        ] as JSONRPC.Object,
        "annotations": readOnly,
    ]

    private static let listActionItems: JSONRPC.Object = [
        "name": Name.actionItems,
        "title": "List action items",
        "description": """
        List the action items from the outlines of the user's meetings: newest meeting first, then in \
        time order. By default only open items: the ones the user has not checked off. Use status "done" \
        for the checked-off items, or "all" for both. Each item has text, done (true when the user \
        checked it off), owner and due when the meeting said them or the user typed them (due is the \
        spoken words, such as "before Friday", not a date), start_seconds and timestamp in the \
        recording, and meeting_id, meeting_title and meeting_start. An item the user added by hand has \
        no start_seconds or timestamp, and comes last in its meeting. stale: true means the transcript \
        changed after the outline was made. Meetings with no outline have no items here; \
        meetings_without_outline counts them, and search_meetings or get_meeting still read them. \
        Filter by meeting start date, by owner (part of the name, without case and accents), by \
        status, by people and by tags.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "from": fromProperty,
                "to": toProperty,
                "owner": [
                    "type": "string",
                    "description": "Only items with this owner: part of the name, without case and accents.",
                ],
                "status": [
                    "type": "string",
                    "enum": ["open", "done", "all"],
                    "default": "open",
                    "description": "open: items the user has not checked off. done: checked-off items. all: both.",
                ],
                "people": peopleProperty,
                "tags": tagsProperty,
                "limit": [
                    "type": "integer",
                    "minimum": 1,
                    "maximum": Limits.actionItemsMax,
                    "default": Limits.actionItemsDefault,
                    "description": "Most action items to return.",
                ],
            ] as JSONRPC.Object,
            "additionalProperties": false,
        ] as JSONRPC.Object,
        "annotations": readOnly,
    ]

    private static let searchMeetings: JSONRPC.Object = [
        "name": Name.search,
        "title": "Search meetings",
        "description": """
        Find meetings where a word or phrase appears in the title, summary or transcript. Matching ignores \
        case and accents. By default (match: phrase) the query is one phrase, so use short keywords; \
        meetings come newest first. With match: all, every word must be in the meeting, in any part of it; \
        meetings with more of the words in one line come first. With match: any, one word is enough; \
        meetings with more of the words come first. In all and any, a word also finds longer words that \
        start with it ("budget" finds "budgets"), and a Hebrew word also finds itself after up to three \
        prefix letters ו ה ב כ ל מ ש ("תקציב" finds "והתקציב"), so type Hebrew words without them. Hebrew \
        points and final letters don't matter. Words shorter than two letters are ignored, and each meeting \
        says its matched_words. Returns match_count and up to \(Limits.snippetsPerMeeting) short snippets \
        for each meeting, the lines with the most words first; a transcript snippet has its timestamp \
        (MM:SS from the recording start), start_seconds and speaker. Pass start_seconds to get_meeting as \
        transcript_from to read around it. people and tags limit the search to meetings with every one of \
        them, and each meeting returns its tags and people as list_meetings does.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "query": [
                    "type": "string",
                    "minLength": Limits.queryMinLength,
                    "description": "Word or phrase to find; with match all or any, the words to find.",
                ],
                "match": [
                    "type": "string",
                    "enum": ["phrase", "all", "any"],
                    "default": "phrase",
                    "description": "phrase: the query as one phrase. all: every word. any: one word or more.",
                ],
                "people": peopleProperty,
                "tags": tagsProperty,
                "from": fromProperty,
                "to": toProperty,
                "limit": [
                    "type": "integer",
                    "minimum": 1,
                    "maximum": Limits.searchMax,
                    "default": Limits.searchDefault,
                    "description": "Most meetings to return.",
                ],
            ] as JSONRPC.Object,
            "required": ["query"],
            "additionalProperties": false,
        ] as JSONRPC.Object,
        "annotations": readOnly,
    ]
}
