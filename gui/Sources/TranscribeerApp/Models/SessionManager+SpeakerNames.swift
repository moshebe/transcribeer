import Foundation
import TranscribeerCore
import TranscribeerSessions

/// Speaker names (`speaker_names` in `meta.json`). `transcript.txt` keeps its
/// labels; readers apply the names (`SpeakerNames.apply`).
extension SessionManager {
    static func speakerNames(_ dir: URL) -> SpeakerNames {
        SpeakerNames(meta: readMeta(dir))
    }

    /// Save `names` as the speaker names of `dir`. Returns `false` when
    /// nothing changed or `meta.json` can't be written safely.
    @discardableResult
    static func setSpeakerNames(_ dir: URL, _ names: SpeakerNames) -> Bool {
        guard metaIsSafeToWrite(dir) else { return false }
        var meta = readMeta(dir)
        guard SpeakerNames(meta: meta) != names else { return false }
        meta[SpeakerNames.metaKey] = names.metaValue
        writeMeta(dir, meta)
        return true
    }

    /// `transcript.txt` with the speaker names applied, or `nil` when the
    /// file can't be read. What copy, exports and the summary get.
    static func namedTranscript(_ dir: URL) -> String? {
        let url = dir.appendingPathComponent(SessionFiles.transcriptFile)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return speakerNames(dir).apply(to: text)
    }

    /// The speaker names for `text`, a new transcript of `dir` that is not
    /// saved yet. Call it before the old transcript is replaced.
    static func speakerNames(_ dir: URL, forNewTranscript text: String) -> SpeakerNames {
        let url = dir.appendingPathComponent(SessionFiles.transcriptFile)
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return speakerNames(dir).carried(from: TranscriptParser.parse(old), to: TranscriptParser.parse(text))
    }

    /// Names of the people of a session, to pick a speaker name from:
    /// participants seen during the recording, then calendar invitees.
    /// Without duplicates, in that order.
    static func people(in meta: [String: Any]) -> [String] {
        let participants = (meta["participants"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
        let event = meta[calendarEventKey] as? [String: Any]
        let invitees = (event?["attendees"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        var seen: Set<String> = []
        return (participants + invitees)
            .compactMap(SpeakerNames.clean)
            .filter { seen.insert($0.lowercased()).inserted }
    }
}

// MARK: - Fix Speakers

extension SessionManager {
    /// What "Fix Speakers" would do with `dir`, or why it can't run.
    static func speakerFixPlan(_ dir: URL, otherLabel: String) -> Result<SpeakerFix.Plan, SpeakerFix.Unavailable> {
        let url = dir.appendingPathComponent(SessionFiles.transcriptFile)
        let transcript = try? String(contentsOf: url, encoding: .utf8)
        return SpeakerFix.plan(
            transcript: transcript ?? "",
            segments: SessionSegments.read(dir),
            hasMicAudio: SourceAudioFiles.preferredURL(in: dir, source: .mic) != nil,
            otherLabel: otherLabel,
        )
    }
}

extension Result {
    /// The error of a failure, `nil` for a success.
    var failureValue: Failure? {
        if case let .failure(error) = self { return error }
        return nil
    }
}
