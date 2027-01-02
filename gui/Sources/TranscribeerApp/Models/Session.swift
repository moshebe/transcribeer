import Foundation
import os
import TranscribeerCore
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "SessionManager")

/// Represents a single recording session directory.
struct Session: Identifiable, Equatable, Sendable {
    let id: String  // directory path
    let path: URL
    let name: String
    let isUntitled: Bool
    let date: Date
    let formattedDate: String
    let duration: String
    let snippet: String
    /// Raw language code stored in `meta.json` (e.g. `"en"`, `"he"`, `"auto"`).
    /// `nil` when the session hasn't been transcribed yet.
    let language: String?
    /// Language WhisperKit auto-detected on the last `auto` transcription.
    /// `nil` when transcribed with an explicit language or not yet transcribed.
    let detectedLanguage: String?
    /// Pipeline artifacts present on disk. Drives the sidebar status icons.
    let hasAudio: Bool
    let hasTranscript: Bool
    let hasSummary: Bool
    /// Wall-clock time the user started recording (written by PipelineRunner
    /// when live-recording). `nil` for imported sessions and pre-existing
    /// sessions recorded before this field was tracked.
    let startedAt: Date?
    /// Wall-clock time the recording finished successfully. `nil` in the
    /// same cases as `startedAt` and also while a recording is still in
    /// progress.
    let endedAt: Date?
    /// The last failed pipeline run, until dismissed or a later run succeeds.
    var lastFailure: SessionFailure?
    /// Tags from `meta.json`, in the order they were added.
    var tags: [String] = []
    /// The people as this meeting names them. `PeopleBook` gives their names.
    var people: [PersonRef] = []
}

/// Detailed data for a selected session.
struct SessionDetail {
    /// `Session.id` of the session these details belong to.
    let sessionID: String
    let name: String
    let notes: String
    let date: String
    let duration: String
    let transcript: String
    let summary: String
    let canTranscribe: Bool
    let canSummarize: Bool
    let audioURL: URL?
    /// Per-session language override, or `nil` to fall back to the global default.
    let language: String?
    /// Language WhisperKit auto-detected on the last `auto` transcription.
    /// `nil` when transcribed with an explicit language or not yet transcribed.
    let detectedLanguage: String?
    /// Meeting participants observed while this session was being recorded,
    /// in the order they were first seen. Empty when no Zoom meeting was
    /// associated, the participants panel stayed closed, or the meeting
    /// exceeded the `maxMeetingParticipants` threshold.
    let participants: [SessionParticipant]
    /// Token/cost record for the last transcription, or `nil` if not tracked.
    let transcriptionUsage: PipelineUsage?
    /// Token/cost record for the last summarization, or `nil` if not tracked.
    let summarizationUsage: PipelineUsage?
    /// Token/cost record of the outline call (`outline_meta`), or `nil`.
    var outlineUsage: PipelineUsage?
    /// The last failed pipeline run, until dismissed or a later run succeeds.
    var lastFailure: SessionFailure?
    /// Stages with a previous result the user can restore.
    var restorableStages: Set<PipelineStage> = []
    /// Tags from `meta.json`, with where each came from.
    var tags = SessionTags()
    /// `outline.json` with its status; `nil` when the session has none.
    var outline: SessionOutline.Loaded?
    /// Names the user gave to the speaker labels (`speaker_names`).
    var speakerNames = SpeakerNames()
    /// People of the session to pick a speaker name from.
    var people: [String] = []
    /// Why "Fix Speakers" is off for this session; `nil` when it can run.
    var speakerFixUnavailable: SpeakerFix.Unavailable? = .noTranscript

    /// The transcript as it is shown, copied and exported: with the speaker names.
    var namedTranscript: String { speakerNames.apply(to: transcript) }
    /// When the user last edited the summary by hand; `nil` for a summary as
    /// the AI wrote it.
    var summaryEditedAt: Date?
    /// The summary read with `summary`, for an edit that starts from it.
    var summaryBase = SessionManager.SummaryBase(completedAt: nil)
}

// MARK: - Session Manager

enum SessionManager {
    /// List session dirs sorted most-recent first.
    ///
    /// Ordering uses each session's logical start time (`Session.date`), which
    /// prefers the `startedAt` wall-clock written during recording and falls
    /// back to the directory's filesystem creation date for imported or
    /// legacy sessions. This keeps split sessions adjacent to their originals
    /// instead of jumping to the top of the list.
    /// Rows come from `SessionListCache`: a folder is read again only when
    /// its files changed.
    static func listSessions(sessionsDir: String) -> [Session] {
        SessionListCache.shared.load(sessionsDir: sessionsDir).sessions
    }

    /// Create a new session directory.
    static func newSession(sessionsDir: String) -> URL {
        let dir = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let name = formatter.string(from: Date())
        var path = dir.appendingPathComponent(name)
        var suffix = 0
        while FileManager.default.fileExists(atPath: path.path) {
            suffix += 1
            path = dir.appendingPathComponent("\(name)-\(suffix)")
        }
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        SessionIndexWriter.shared.sessionChanged(path)
        return path
    }

    static func sessionRow(_ dir: URL) -> Session {
        sessionRow(dir, meta: readMeta(dir))
    }

    static func sessionRow(_ dir: URL, meta: [String: Any]) -> Session {
        let rawName = meta["name"] as? String ?? ""
        let displayName = rawName.isEmpty ? dir.lastPathComponent : rawName
        let startedAt = parseDate(meta["startedAt"])
        // Prefer the recorded wall-clock start over the directory's creation
        // date so sessions created by `SessionSplitter` (and any future
        // back-dated flows) sort next to their originals. Falls back to the
        // filesystem creation date for imports and pre-`startedAt` sessions.
        let sortDate = startedAt ?? creationDate(of: dir)
        let fileManager = FileManager.default
        let hasTranscript = fileManager.fileExists(
            atPath: dir.appendingPathComponent("transcript.txt").path,
        )
        let hasSummary = fileManager.fileExists(
            atPath: dir.appendingPathComponent("summary.md").path,
        )

        return Session(
            id: dir.path,
            path: dir,
            name: displayName,
            isUntitled: rawName.isEmpty,
            date: sortDate,
            formattedDate: dateFormatter.string(from: sortDate),
            duration: audioDuration(dir),
            snippet: snippet(dir),
            language: meta["language"] as? String,
            detectedLanguage: meta["detected_language"] as? String,
            hasAudio: audioURL(in: dir) != nil,
            hasTranscript: hasTranscript,
            hasSummary: hasSummary,
            startedAt: startedAt,
            endedAt: parseDate(meta["endedAt"]),
            lastFailure: failure(in: meta),
            tags: SessionTags(meta: meta).tags,
            people: PersonRef.all(in: meta),
        )
    }

    /// - Parameter otherLabel: the label of the other side in a call, whose
    ///   lines "Fix Speakers" keeps.
    static func sessionDetail(_ dir: URL, selfLabel: String = "You") -> SessionDetail {
        let meta = readMeta(dir)
        let txPath = dir.appendingPathComponent("transcript.txt")
        let smPath = dir.appendingPathComponent("summary.md")
        let audio = audioURL(in: dir)

        return SessionDetail(
            sessionID: dir.path,
            name: meta["name"] as? String ?? "",
            notes: meta["notes"] as? String ?? "",
            date: dateFormatter.string(from: parseDate(meta["startedAt"]) ?? creationDate(of: dir)),
            duration: audioDuration(dir),
            transcript: (try? String(contentsOf: txPath, encoding: .utf8)) ?? "",
            summary: (try? String(contentsOf: smPath, encoding: .utf8)) ?? "",
            canTranscribe: audio != nil,
            canSummarize: FileManager.default.fileExists(atPath: txPath.path),
            audioURL: audio,
            language: meta["language"] as? String,
            detectedLanguage: meta["detected_language"] as? String,
            participants: SessionFiles.participants(from: meta),
            transcriptionUsage: (meta["transcription_meta"] as? [String: Any])
                .flatMap(PipelineUsage.init(dict:)),
            summarizationUsage: (meta["summarization_meta"] as? [String: Any])
                .flatMap(PipelineUsage.init(dict:)),
            outlineUsage: (meta[outlineUsageKey] as? [String: Any]).flatMap(PipelineUsage.init(dict:)),
            lastFailure: failure(in: meta),
            restorableStages: Set(PipelineStage.allCases.filter { hasPrevious($0, in: dir) }),
            tags: SessionTags(meta: meta),
            outline: SessionOutline.load(folder: dir),
            speakerNames: SpeakerNames(meta: meta),
            people: people(in: meta, book: PeopleDirectory.shared.book(for: dir)),
            speakerFixUnavailable: speakerFixPlan(dir, selfLabel: selfLabel).failureValue,
            summaryEditedAt: summaryEditedAt(in: meta),
            summaryBase: SummaryBase(meta: meta),
        )
    }

    // MARK: - Meta

    static func readMeta(_ dir: URL) -> [String: Any] {
        SessionFiles.readMeta(dir)
    }

    /// Returns `false` when nothing was written.
    @discardableResult
    static func writeMeta(_ dir: URL, _ data: [String: Any]) -> Bool {
        // Logged inside; writing now would lose the file's fields.
        guard metaIsSafeToWrite(dir) else { return false }
        let path = dir.appendingPathComponent("meta.json")
        do {
            let jsonData = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
            try jsonData.write(to: path, options: .atomic)
            SessionIndexWriter.shared.sessionChanged(dir)
            return true
        } catch {
            logger.error(
                "meta.json write failed: \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    static func setName(_ dir: URL, _ name: String, source: SessionNameSource = .user) {
        var data = readMeta(dir)
        data["name"] = name
        data["name_source"] = source.rawValue
        writeMeta(dir, data)
    }

    static func setNotes(_ dir: URL, _ notes: String) {
        var data = readMeta(dir)
        data["notes"] = notes
        writeMeta(dir, data)
    }

    /// Persist wall-clock recording window for a session. Called by
    /// PipelineRunner at record start (`endedAt` nil) and again when the
    /// capture finishes successfully. Written as ISO-8601 so it's both
    /// human-readable and unambiguous across time zones.
    static func setRecordingTimes(_ dir: URL, startedAt: Date?, endedAt: Date?) {
        var data = readMeta(dir)
        let fmt = isoFormatter
        if let startedAt {
            data["startedAt"] = fmt.string(from: startedAt)
        } else {
            data.removeValue(forKey: "startedAt")
        }
        if let endedAt {
            data["endedAt"] = fmt.string(from: endedAt)
        } else {
            data.removeValue(forKey: "endedAt")
        }
        writeMeta(dir, data)
    }

    /// Merge a fresh observation of meeting participants into the session's
    /// persisted list. Called by the participants recorder while a recording
    /// is in progress; safe to call repeatedly — existing entries are updated,
    /// new names appended. Call-order semantics:
    ///
    /// - Match by `name` (case-sensitive).
    /// - Existing entry: `firstSeenAt` preserved, `lastSeenAt` bumped, role
    ///   flags OR-ed (once someone was host, they stay "was host" in history).
    /// - New entry: appended in the order it appears in `observed`.
    ///
    /// Returns the merged list so the caller can re-render without re-reading.
    @discardableResult
    static func appendParticipants(
        _ dir: URL,
        observed: [SessionParticipant],
    ) -> [SessionParticipant] {
        var data = readMeta(dir)
        let existing = SessionFiles.participants(from: data)
        let merged = mergeParticipants(existing: existing, observed: observed)
        if merged == existing { return merged }
        data["participants"] = merged.map(encodeParticipant)
        writeMeta(dir, data)
        return merged
    }

    /// Pure merge logic. Extracted for unit testing.
    static func mergeParticipants(
        existing: [SessionParticipant],
        observed: [SessionParticipant],
    ) -> [SessionParticipant] {
        var byName: [String: SessionParticipant] = [:]
        var order: [String] = []
        for participant in existing {
            byName[participant.name] = participant
            order.append(participant.name)
        }
        for observation in observed {
            if let prior = byName[observation.name] {
                byName[observation.name] = prior.merged(with: observation)
            } else {
                byName[observation.name] = observation
                order.append(observation.name)
            }
        }
        return order.compactMap { byName[$0] }
    }

    /// Meeting participants observed while `dir` was recorded.
    static func participants(_ dir: URL) -> [SessionParticipant] {
        SessionFiles.participants(from: readMeta(dir))
    }

    private static func encodeParticipant(_ participant: SessionParticipant) -> [String: Any] {
        participant.dict(using: isoFormatter)
    }

    static func setLanguage(_ dir: URL, _ language: String?) {
        var data = readMeta(dir)
        if let language, !language.isEmpty {
            data["language"] = language
        } else {
            data.removeValue(forKey: "language")
        }
        writeMeta(dir, data)
    }

    /// Raw audio length in seconds, used to rederive transcription cost from
    /// the price-per-minute catalog. `nil` when no audio file is present.
    static func audioDurationSeconds(in dir: URL) -> Double? {
        SessionListCache.shared.audioSeconds(in: dir)
    }

    static func displayName(_ dir: URL) -> String {
        let name = readMeta(dir)["name"] as? String ?? ""
        return name.isEmpty ? dir.lastPathComponent : name
    }

    // MARK: - Destructive operations

    /// Move a session directory to the Trash. Returns `true` on success.
    @discardableResult
    static func deleteSession(_ dir: URL) -> Bool {
        guard (try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)) != nil else { return false }
        SessionIndexWriter.shared.sessionRemoved(dir)
        return true
    }

    /// Sweep abandoned session directories. Moves to Trash any session that:
    /// - has no `audio.m4a` / `audio.wav` (pipeline never merged capture),
    /// - has no `transcript.txt` / `summary.md` (no downstream artifact to
    ///   salvage),
    /// - has no capture sidecar over `minRecoverableCaptureBytes` (an
    ///   interrupted recording, kept for `RecordingRecovery`),
    /// - has no capture file written in the last `captureQuietPeriod`, and
    /// - is older than `minAge` (defensive — prevents clobbering a recording
    ///   that started moments before launch if the app is restarted fast).
    ///
    /// Meant to run once at app launch to clean up sessions left behind by
    /// auto-record flicker (Zoom camera toggling creates multiple short-lived
    /// start attempts that never complete).
    ///
    /// Returns the list of directories that were trashed.
    @discardableResult
    static func gcAbandonedSessions(
        sessionsDir: String,
        now: Date = Date(),
        minAge: TimeInterval = 60,
    ) -> [URL] {
        let dir = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey],
            options: .skipsHiddenFiles,
        ) else { return [] }

        var trashed: [URL] = []
        for entry in contents {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  isAbandoned(sessionDir: entry, now: now, minAge: minAge)
            else { continue }
            if (try? FileManager.default.trashItem(at: entry, resultingItemURL: nil)) != nil {
                SessionIndexWriter.shared.sessionRemoved(entry)
                trashed.append(entry)
            }
        }
        return trashed
    }

    /// Pure predicate, exposed for tests. A session is abandoned when it has
    /// neither a canonical audio artifact nor a transcript/summary, and is old
    /// enough that we're confident it's not an in-flight recording.
    static func isAbandoned(
        sessionDir: URL,
        now: Date = Date(),
        minAge: TimeInterval = 60,
    ) -> Bool {
        let fm = FileManager.default
        let hasM4A = fm.fileExists(atPath: sessionDir.appendingPathComponent("audio.m4a").path)
        let hasWAV = fm.fileExists(atPath: sessionDir.appendingPathComponent("audio.wav").path)
        let hasTranscript = fm.fileExists(
            atPath: sessionDir.appendingPathComponent("transcript.txt").path,
        )
        let hasSummary = fm.fileExists(
            atPath: sessionDir.appendingPathComponent("summary.md").path,
        )
        if hasM4A || hasWAV || hasTranscript || hasSummary { return false }
        // A recording or mix in progress (this or another app instance), at
        // any size: never trash it.
        if isCaptureBeingWritten(in: sessionDir, now: now) { return false }
        // An interrupted recording (crash, quit, logout) leaves only its CAF
        // sidecars. Keep it: `RecordingRecovery` mixes it at launch.
        if hasRecoverableCapture(in: sessionDir) { return false }

        return now.timeIntervalSince(referenceDate(of: sessionDir)) >= minAge
    }

    /// Smallest capture sidecar worth keeping: about 5–10 s of audio.
    /// Smaller ones come from auto-record flicker and are swept.
    static let minRecoverableCaptureBytes: UInt64 = 1_000_000

    /// True when any `audio.*.caf` sidecar in `sessionDir` is larger than
    /// `minRecoverableCaptureBytes`. A missing or unreadable folder is false.
    static func hasRecoverableCapture(in sessionDir: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sessionDir.path) else {
            return false
        }
        return names.contains { name in
            guard name.hasPrefix("audio."), name.hasSuffix(".caf") else { return false }
            let path = sessionDir.appendingPathComponent(name).path
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
            return size > minRecoverableCaptureBytes
        }
    }

    /// When the session started: `startedAt` from `meta.json`, else the
    /// folder's creation date.
    static func referenceDate(of sessionDir: URL) -> Date {
        parseDate(readMeta(sessionDir)["startedAt"]) ?? creationDate(of: sessionDir)
    }

    // MARK: - Helpers

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d, yyyy HH:mm"
        return fmt
    }()

    /// ISO-8601 with fractional seconds, shared with the MCP server's reader
    /// (`SessionFiles`) so all dates in `meta.json` round-trip the same way.
    static var isoFormatter: ISO8601DateFormatter { SessionFiles.isoFormatter }

    private static func parseDate(_ raw: Any?) -> Date? {
        SessionFiles.parseDate(raw)
    }

    private static func creationDate(of dir: URL) -> Date {
        SessionFiles.creationDate(of: dir)
    }

    /// Locate the audio file in a session directory (M4A preferred, WAV fallback).
    static func audioURL(in dir: URL) -> URL? {
        SessionFiles.audioURL(in: dir)
    }

    /// Audio duration as `M:SS`, or "—" without readable audio.
    private static func audioDuration(_ dir: URL) -> String {
        guard let duration = SessionListCache.shared.audioSeconds(in: dir) else { return "—" }
        let seconds = Int(duration)
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    private static func snippet(_ dir: URL) -> String {
        // Prefer the LLM-authored one-sentence description written for the
        // sidebar; fall back to the summary then the transcript.
        let descriptionPath = dir.appendingPathComponent("description.txt")
        if let text = try? String(contentsOf: descriptionPath, encoding: .utf8),
           let first = firstNonEmptyLine(text) {
            return String(first.prefix(120))
        }
        let summaryPath = dir.appendingPathComponent("summary.md")
        if let text = try? String(contentsOf: summaryPath, encoding: .utf8),
           let first = SummaryPreviewLine.make(from: text) {
            return String(first.prefix(120))
        }
        let transcriptPath = dir.appendingPathComponent("transcript.txt")
        if let text = try? String(contentsOf: transcriptPath, encoding: .utf8) {
            // Prefer the parsed shape so special tokens and `[MM:SS]` headers
            // don't leak into the sidebar. Fall back to sanitized raw text for
            // transcripts that don't match the speaker-line format.
            if let firstLine = TranscriptFormatter.parse(text).first, !firstLine.text.isEmpty {
                return String(firstLine.text.prefix(120))
            }
            if let first = firstNonEmptyLine(text) {
                return String(TranscriptFormatter.sanitize(first).prefix(120))
            }
        }
        return ""
    }

    private static func firstNonEmptyLine(_ text: String) -> String? {
        text.components(separatedBy: .newlines)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}
