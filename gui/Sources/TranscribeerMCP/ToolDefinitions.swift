import Foundation

/// The `tools/list` entries. The model reads these descriptions to decide
/// what to call, so they say what each tool returns and what it costs.
extension MeetingTools {
    enum Name {
        static let list = "list_meetings"
        static let get = "get_meeting"
        static let search = "search_meetings"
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
    }

    /// In a fixed order, so clients can cache the list.
    static let definitions: [JSONRPC.Object] = [listMeetings, getMeeting, searchMeetings]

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

    private static let listMeetings: JSONRPC.Object = [
        "name": Name.list,
        "title": "List meetings",
        "description": """
        List the user's recorded meetings, newest first. Filter by start date and by text in the title. \
        Each meeting has: id, title, start and end (local time, ISO 8601), duration_seconds, participants \
        (names seen in the call, else the calendar invitees), a one-line description when one exists, and \
        has_transcript / has_summary. Fields that are unknown are left out. Returns at most `limit` meetings; \
        when there are more, pass `nextCursor` back as `cursor` for the next page.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "from": fromProperty,
                "to": toProperty,
                "query": [
                    "type": "string",
                    "description": "Case-insensitive text to find in the meeting title.",
                ],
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
        (Markdown, null when there is none). The transcript is left out unless include_transcript is true. \
        The transcript comes in pages of transcript_max_chars characters, one line per turn as \
        "[MM:SS] Speaker: text"; when transcript.next_offset is not null, call again with \
        transcript_offset set to it to read on. Read the summary first and fetch the transcript only when \
        you need the exact words.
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
                    "description": "Character where the transcript page starts.",
                ],
                "transcript_max_chars": [
                    "type": "integer",
                    "minimum": Limits.transcriptMin,
                    "maximum": Limits.transcriptMax,
                    "default": Limits.transcriptDefault,
                    "description": "Most transcript characters to return.",
                ],
            ] as JSONRPC.Object,
            "required": ["id"],
            "additionalProperties": false,
        ] as JSONRPC.Object,
        "annotations": readOnly,
    ]

    private static let searchMeetings: JSONRPC.Object = [
        "name": Name.search,
        "title": "Search meetings",
        "description": """
        Find meetings where a word or phrase appears in the title, summary or transcript. Matching ignores \
        case and accents and looks for the query as one phrase, so use short keywords. Returns meetings \
        newest first with match_count and up to \(Limits.snippetsPerMeeting) short snippets each; a \
        transcript snippet has its timestamp (MM:SS from the recording start) and speaker. Use get_meeting \
        for more.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "query": [
                    "type": "string",
                    "minLength": Limits.queryMinLength,
                    "description": "Word or phrase to find.",
                ],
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
