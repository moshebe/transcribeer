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

    /// Names of the people of a session, to pick a speaker name from: people
    /// seen during the recording, then the invited people with the user's
    /// edits. An email address is not a name.
    static func people(in meta: [String: Any], book: PeopleBook? = nil) -> [String] {
        SessionFiles.people(from: meta, book: book).filter { !$0.contains("@") }.compactMap(SpeakerNames.clean)
    }
}

// MARK: - Fix Speakers

extension SessionManager {
    /// What "Fix Speakers" would do with `dir`, or why it can't run.
    static func speakerFixPlan(_ dir: URL, selfLabel: String) -> Result<SpeakerFix.Plan, SpeakerFix.Unavailable> {
        let url = dir.appendingPathComponent(SessionFiles.transcriptFile)
        let transcript = try? String(contentsOf: url, encoding: .utf8)
        return SpeakerFix.plan(
            transcript: transcript ?? "",
            segments: SessionSegments.read(dir),
            hasMicAudio: speakerFixAudio(dir) != nil,
            selfLabel: selfLabel,
        )
    }
}

extension SessionManager {
    /// The audio that Fix Speakers separates: the microphone recording, or
    /// `audio.m4a` when the recordings belong to a longer meeting (a split by
    /// an older version, `SourceAudioFiles.outliveMixedAudio`).
    static func speakerFixAudio(_ dir: URL) -> URL? {
        if let mic = SourceAudioFiles.preferredURL(in: dir, source: .mic) { return mic }
        return SourceAudioFiles.outliveMixedAudio(in: dir) ? audioURL(in: dir) : nil
    }
}

extension Result {
    /// The error of a failure, `nil` for a success.
    var failureValue: Failure? {
        if case let .failure(error) = self { return error }
        return nil
    }
}
