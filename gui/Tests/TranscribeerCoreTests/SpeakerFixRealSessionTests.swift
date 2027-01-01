import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerCore

/// Runs "Fix Speakers" with the real diarizer on copies of real sessions.
/// Off unless `TRANSCRIBEER_FIX_SPEAKERS_DIR` names a folder of session
/// copies. Prints only counts, labels and times, never text.
struct SpeakerFixRealSessionTests {
    static let folder = ProcessInfo.processInfo.environment["TRANSCRIBEER_FIX_SPEAKERS_DIR"]

    @Test("Fix Speakers on copies of real sessions", .enabled(if: folder != nil))
    func realSessions() async throws {
        let root = URL(fileURLWithPath: try #require(Self.folder))
        let sessions = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter(\.hasDirectoryPath)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for session in sessions {
            let transcript = try String(contentsOf: session.appendingPathComponent("transcript.txt"), encoding: .utf8)
            let micURL = try #require(SourceAudioFiles.preferredURL(in: session, source: .mic))
            let timing = Self.timing(session)
            let micOffset = DualSourceTranscriber.streamOffsets(timing).mic
            let plan = try SpeakerFix.plan(
                transcript: transcript, segments: SessionSegments.read(session), hasMicAudio: true, otherLabel: "Them"
            ).get()
            let audioSeconds = SessionFiles.audioDurationSeconds(of: micURL) ?? 0
            let started = Date()
            let fixed = try await SpeakerFix.run(
                plan,
                micURL: micURL,
                micOffset: micOffset,
                options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: true)
            ) { url, count in
                try await DiarizationService.diarize(audioURL: url, numSpeakers: count)
            }
            let seconds = Date().timeIntervalSince(started)
            let before = TranscriptParser.parse(transcript)
            let after = TranscriptParser.parse(TranscriptFormatter.formatDual(fixed))
            print(
                """
                [fix-speakers] \(session.lastPathComponent) audio=\(Int(audioSeconds))s took=\(Int(seconds))s \
                linesBefore=\(before.count) linesAfter=\(after.count) \
                before=\(Self.counts(before)) after=\(Self.counts(after)) \
                wordsBefore=\(Self.words(before)) wordsAfter=\(Self.words(after))
                """
            )
            #expect(Self.words(before) == Self.words(after), "no word is lost or added")
        }
    }

    private static func counts(_ lines: [TranscriptLine]) -> [String: Int] {
        Dictionary(grouping: lines, by: \.speaker).mapValues(\.count)
    }

    private static func words(_ lines: [TranscriptLine]) -> Int {
        lines.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    private static func timing(_ session: URL) -> DualSourceTranscriber.TimingInfo {
        let url = session.appendingPathComponent("timing.json")
        let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        return .init(micStartEpoch: json["micStartEpoch"] as? Double, sysStartEpoch: json["sysStartEpoch"] as? Double)
    }
}
