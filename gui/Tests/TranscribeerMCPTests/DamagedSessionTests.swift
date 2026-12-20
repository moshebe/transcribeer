import Foundation
import Testing
@testable import TranscribeerMCP
@testable import TranscribeerSessions

/// Session folders with damaged or unusual files: the server must answer, not
/// trap, and must not hide data it can still read.
struct DamagedSessionTests {
    // MARK: - Numbers that don't fit Int

    @Test(
        "A damaged duration in meta.json is left out, not converted to Int",
        arguments: [
            ["transcription_meta": ["audio_seconds": 1e300]],
            ["transcription_meta": ["audio_seconds": -5]],
            ["startedAt": "2026-01-01T09:00:00Z", "endedAt": "9999-12-31T23:59:59Z"],
        ] as [[String: Any]],
    )
    func damagedDuration(meta: [String: Any]) throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("damaged", meta: meta)
        let harness = ServerHarness(root: temp.root)
        let meeting = try #require((harness.toolJSON("list_meetings")["meetings"] as? [[String: Any]])?.first)
        #expect(meeting["duration_seconds"] == nil)
        #expect(try harness.toolJSON("get_meeting", ["id": "damaged"])["duration_seconds"] == nil)
    }

    @Test("A huge transcript timestamp parses as 0 instead of overflowing Int")
    func hugeTimestamp() throws {
        let transcript = "[9999999999999999:00:00 -> 9999999999999999:00:01] You: hello there\n"
            + "[99999999999999999999:00 -> 00:01] Them: hello back"
        let lines = TranscriptParser.parse(transcript)
        #expect(lines.map(\.start) == [0, 0])

        let temp = try TempSessions()
        defer { temp.remove() }
        try temp.addSession("huge", meta: ["name": "Huge"], files: ["transcript.txt": transcript])
        let harness = ServerHarness(root: temp.root)
        let search = try harness.toolJSON("search_meetings", ["query": "hello"])
        let snippets = try #require((search["meetings"] as? [[String: Any]])?.first?["snippets"] as? [[String: Any]])
        #expect(snippets.compactMap { $0["start_seconds"] as? Int } == [0, 0])
        let page = try harness.toolJSON("get_meeting", ["id": "huge", "include_transcript": true])["transcript"]
        #expect(((page as? [String: Any])?["text"] as? String)?.hasPrefix("[00:00] You: hello there") == true)
    }

    @Test("formatTimestamp shows 00:00 for values that aren't a time span", arguments: [
        Double.infinity, -.infinity, .nan, -1, 1e300,
    ])
    func formatInvalidSeconds(seconds: Double) {
        #expect(TranscriptParser.formatTimestamp(seconds) == "00:00")
    }

    @Test("wholeSeconds rounds valid spans and rejects the rest")
    func wholeSeconds() {
        #expect(MeetingTools.wholeSeconds(1_708.75) == 1_709)
        #expect(MeetingTools.wholeSeconds(.nan) == nil)
        #expect(MeetingTools.wholeSeconds(-1) == nil)
        #expect(MeetingTools.wholeSeconds(1e19) == nil)
    }

    // MARK: - Large files

    /// A PCM WAV file of `dataBytes` zero bytes, written sparse so the test
    /// doesn't write tens of megabytes.
    static func writeSilentWAV(to url: URL, dataBytes: UInt32, sampleRate: UInt32 = 16_000) throws {
        var header = Data()
        func append(_ text: String) { header.append(contentsOf: Array(text.utf8)) }
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        append("RIFF"); append(UInt32(36) + dataBytes); append("WAVE")
        append("fmt "); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(sampleRate); append(sampleRate * 2); append(UInt16(2)); append(UInt16(16))
        append("data"); append(dataBytes)
        try header.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(header.count) + UInt64(dataBytes))
        try handle.close()
    }

    @Test("An audio file over the 32 MiB read cap still gives a duration")
    func largeAudio() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let folder = try temp.addSession("long", meta: ["name": "Long"])
        let dataBytes = UInt32(SessionStore.maxFileBytes + 2 * 1_024 * 1_024)
        try Self.writeSilentWAV(to: folder.appendingPathComponent("audio.wav"), dataBytes: dataBytes)

        let store = SessionStore(root: temp.root)
        let duration = try #require(store.durationSeconds(of: store.session(id: "long")))
        #expect(abs(duration - Double(dataBytes) / 2 / 16_000) < 0.01)
    }

    @Test("A transcript over the read cap is listed, and get_meeting says why it can't be read")
    func largeTranscript() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let folder = try temp.addSession("big", meta: ["name": "Big"], files: ["transcript.txt": "x"])
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("transcript.txt"))
        try handle.truncate(atOffset: UInt64(SessionStore.maxFileBytes + 1))
        try handle.close()

        let harness = ServerHarness(root: temp.root)
        let meeting = try #require((harness.toolJSON("list_meetings")["meetings"] as? [[String: Any]])?.first)
        #expect(meeting["has_transcript"] as? Bool == true)
        let result = try harness.callTool("get_meeting", ["id": "big", "include_transcript": true])
        #expect(result["isError"] as? Bool == true)
        #expect(ServerHarness.text(of: result)?.contains("larger than 32 MB") == true)
    }

    // MARK: - Plain-text transcripts

    @Test("search_meetings finds text in a transcript without timestamps, as get_meeting shows it")
    func plainTextTranscript() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        let transcript = "We agreed on the launch\ndate for the beta.\nThe launch is in March."
        try temp.addSession("plain", meta: ["name": "Notes"], files: ["transcript.txt": transcript])
        let harness = ServerHarness(root: temp.root)

        let page = try harness.toolJSON("get_meeting", ["id": "plain", "include_transcript": true])["transcript"]
        let shown = try #require((page as? [String: Any])?["text"] as? String)
        #expect(shown.contains("launch date"), "get_meeting joins the lines")

        let json = try harness.toolJSON("search_meetings", ["query": "launch date"])
        let meeting = try #require((json["meetings"] as? [[String: Any]])?.first)
        let snippets = try #require(meeting["snippets"] as? [[String: Any]])
        #expect(snippets.count == 1)
        #expect(snippets.first?["source"] as? String == "transcript")
        #expect(snippets.first?["timestamp"] == nil)
        #expect(try harness.toolJSON("search_meetings", ["query": "launch"])["total_meetings"] as? Int == 1)
        let launch = try harness.toolJSON("search_meetings", ["query": "launch"])
        #expect((launch["meetings"] as? [[String: Any]])?.first?["match_count"] as? Int == 2)
    }

    // MARK: - Paging

    @Test("A meeting recorded between two list_meetings pages doesn't repeat one")
    func pagingWithNewMeeting() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        for day in 1...4 {
            try temp.addSession("s\(day)", meta: ["startedAt": "2026-10-0\(day)T09:00:00Z"])
        }
        let harness = ServerHarness(root: temp.root)
        let first = try harness.toolJSON("list_meetings", ["limit": 2])
        try temp.addSession("s5", meta: ["startedAt": "2026-10-05T09:00:00Z"])
        let second = try harness.toolJSON("list_meetings", ["limit": 2, "cursor": try #require(first["nextCursor"])])
        #expect((second["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["s2", "s1"])
        #expect(second["nextCursor"] == nil)
    }

    @Test("Meetings with the same start time page by id without loss")
    func pagingSameStart() throws {
        let temp = try TempSessions()
        defer { temp.remove() }
        for id in ["a", "b", "c"] {
            try temp.addSession(id, meta: ["startedAt": "2026-10-01T09:00:00.123Z"])
        }
        let harness = ServerHarness(root: temp.root)
        var ids: [String] = []
        var cursor: Any?
        repeat {
            var args: [String: Any] = ["limit": 1]
            if let cursor { args["cursor"] = cursor }
            let page = try harness.toolJSON("list_meetings", args)
            ids += (page["meetings"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            cursor = page["nextCursor"]
        } while cursor != nil && ids.count < 10
        #expect(ids == ["c", "b", "a"])
    }
}
