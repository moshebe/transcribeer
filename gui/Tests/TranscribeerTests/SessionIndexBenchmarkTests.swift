import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Time and size of `index.jsonl` for 500 fake sessions. Off by default:
/// run with `TRANSCRIBEER_INDEX_BENCH=1 swift test --filter SessionIndexBenchmarkTests`.
struct SessionIndexBenchmarkTests {
    static let count = 500

    @Test(
        "Rebuild and one change for 500 sessions",
        .enabled(if: ProcessInfo.processInfo.environment["TRANSCRIBEER_INDEX_BENCH"] != nil),
    )
    func benchmark() throws {
        for withAudio in [false, true] {
            let root = try Self.makeSessions(withAudio: withAudio)
            defer { try? FileManager.default.removeItem(at: root) }
            let writer = SessionIndexWriter(delay: .milliseconds(10))

            let start = Date()
            writer.configure(sessionsDir: root.path, enabled: true)
            writer.waitForQueue()
            let rebuild = Date().timeIntervalSince(start)

            let index = root.appendingPathComponent(SessionIndex.fileName)
            let data = try Data(contentsOf: index)
            let lines = data.split(separator: UInt8(ascii: "\n")).count
            #expect(lines == Self.count)

            let changeStart = Date()
            writer.sessionChanged(root.appendingPathComponent(Self.id(7)))
            writer.flush()
            let change = Date().timeIntervalSince(changeStart)

            let perLine = Double(data.count) / Double(lines)
            print(
                "index bench audio=\(withAudio) sessions=\(Self.count)",
                "rebuild=\(Int(rebuild * 1_000)) ms change=\(Int(change * 1_000)) ms",
                "size=\(data.count) bytes (\(Int(perLine)) per line)",
            )
        }
    }

    static func id(_ number: Int) -> String {
        String(format: "2026-%02d-%02d-%04d", number % 12 + 1, number % 28 + 1, number)
    }

    /// Sessions with invented names, a calendar event, tags, a transcript, a
    /// summary, a description and, with `withAudio`, a 1-second WAV file.
    static func makeSessions(withAudio: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wav = wavData(seconds: 1)
        let transcript = (0..<200).map { line in
            let time = TranscriptParser.formatTimestamp(Double(line))
            return "[\(time) -> \(time)] Speaker \(line % 3): We talk about the plan for item \(line)."
        }.joined(separator: "\n")
        for number in 0..<count {
            let folder = root.appendingPathComponent(id(number), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let day = String(format: "2026-%02d-%02dT10:00:00.000Z", number % 12 + 1, number % 28 + 1)
            let meta: [String: Any] = [
                "name": "Planning meeting \(number)",
                "startedAt": day,
                "language": "en",
                "tags": number.isMultiple(of: 3) ? ["1:1"] : ["Team sync", "hiring"],
                "participants": [
                    ["name": "Alex Kim", "isMe": true, "firstSeenAt": day, "lastSeenAt": day],
                    ["name": "Person \(number % 40)", "firstSeenAt": day, "lastSeenAt": day],
                    ["name": "Person \((number + 7) % 40)", "firstSeenAt": day, "lastSeenAt": day],
                ],
                "calendar_event": [
                    "title": "Planning meeting \(number)",
                    "organizer": "person\(number % 40)@example.com",
                    "attendees": [
                        ["name": "Person \(number % 40)", "email": "person\(number % 40)@example.com"],
                        ["name": "Person \((number + 11) % 40)", "email": "p\(number)@example.com"],
                        ["email": "guest\(number % 9)@example.org"],
                    ],
                ],
            ]
            try JSONSerialization.data(withJSONObject: meta).write(to: folder.appendingPathComponent("meta.json"))
            try transcript.write(
                to: folder.appendingPathComponent("transcript.txt"),
                atomically: false,
                encoding: .utf8,
            )
            try "## Overview\nThe team agreed on the plan.\n"
                .write(to: folder.appendingPathComponent("summary.md"), atomically: false, encoding: .utf8)
            try "The team agreed on the plan for the next quarter and who sends the numbers."
                .write(to: folder.appendingPathComponent("description.txt"), atomically: false, encoding: .utf8)
            if withAudio { try wav.write(to: folder.appendingPathComponent("audio.wav")) }
        }
        return root
    }

    /// 16 kHz mono 16-bit PCM silence.
    static func wavData(seconds: Int) -> Data {
        let rate: UInt32 = 16_000
        let bytes = UInt32(seconds) * rate * 2
        var data = Data()
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(rate)
        append(rate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(bytes)
        data.append(Data(count: Int(bytes)))
        return data
    }
}
