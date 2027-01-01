import AVFoundation
import Foundation
import os
import TranscribeerCore
import TranscribeerSessions

/// Splits an existing recording at a given timestamp into two sessions:
/// the original is truncated to `[0, splitTime]` and a freshly created
/// session holds `[splitTime, duration]` with all timestamps shifted to
/// start at zero.
///
/// Every audio file is cut: `audio.m4a` (or `audio.wav`) and the microphone
/// and system recordings (`audio.mic.*`, `audio.sys.*`), with a `timing.json`
/// for each half (`SessionSplitter+Audio.swift`). So re-transcribe and Fix
/// Speakers work on each half and never reach the other one.
/// `segments.json` is split with the same rule as `transcript.txt`.
///
/// All parts are cut first, in a hidden folder of the session. Only when
/// every cut is good are the files swapped, and a failed swap is undone: a
/// split that fails leaves the meeting as it was.
enum SessionSplitter {
    // MARK: - Errors

    enum SplitError: LocalizedError {
        case noAudio
        case invalidTime(TimeInterval, TimeInterval)
        case audioDurationUnknown
        case sessionInUse
        case notEnoughSpace(needed: Int64, available: Int64)
        case cutFailed(file: String, reason: String)
        case saveFailed(String)

        var errorDescription: String? {
            let unchanged = "The meeting was not changed."
            return switch self {
            case .noAudio:
                "The meeting has no audio to split."
            case let .invalidTime(time, duration):
                "Split time \(Int(time))s is outside the recording (0…\(Int(duration))s)."
            case .audioDurationUnknown:
                "Could not read the recording's duration."
            case .sessionInUse:
                "A job runs on this meeting. Split it when the job ends. \(unchanged)"
            case let .notEnoughSpace(needed, available):
                "Not enough free disk space: the split needs about \(Self.bytes(needed)), "
                    + "and \(Self.bytes(available)) is free. \(unchanged)"
            case let .cutFailed(file, reason):
                "Could not cut \(file): \(reason). \(unchanged)"
            case let .saveFailed(reason):
                "Could not save the split: \(reason). \(unchanged)"
            }
        }

        private static func bytes(_ count: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
        }
    }

    private static let logger = Logger(subsystem: "com.transcribeer", category: "SessionSplitter")

    /// Minimum distance from either edge we require before allowing a split.
    /// Mirrors the view-level disable threshold so the two stay in sync.
    static let minEdgeDistance: TimeInterval = 1.0

    /// Meta keys the second half gets from the first: the context of the
    /// meeting, so a filter by tag or person finds both halves.
    static let carriedMetaKeys = [
        SessionTags.tagsKey, SessionTags.sourcesKey, SessionTags.removedKey,
        SessionManager.calendarEventKey, SessionManager.calendarRemovedKey, SessionManager.calendarInSummaryKey,
        "participants", SessionPeople.editsKey, SpeakerNames.metaKey, "language", "detected_language",
    ]

    /// Sessions that are being cut now: a second split of the same meeting waits.
    @MainActor private static var splitting: Set<String> = []
    static let stagingPrefix = ".split-"

    /// Remove the work folders that a crash during a split left behind. They
    /// hold copies of audio only: the originals move into place at the end.
    /// Call it at launch, before a split can start.
    static func removeLeftovers(sessionsDir: String) {
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        for dir in SessionFolders.list(root) {
            let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where name.hasPrefix(stagingPrefix) {
                try? fileManager.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    // MARK: - Public API

    /// Split `sessionDir` at `splitTime` (seconds into the recording).
    ///
    /// - Parameters:
    ///   - isInUse: true while a job runs on the session. Checked before the
    ///     cut and again before the files are swapped.
    ///   - freeSpace: free bytes on the volume of a folder.
    /// - Returns: URL of the newly created session holding the tail of the
    ///   recording.
    @MainActor
    static func split(
        session sessionDir: URL,
        at splitTime: TimeInterval,
        sessionsDir: String,
        exportFormats: [String],
        isInUse: @MainActor () -> Bool = { false },
        freeSpace: (URL) -> Int64? = volumeFreeSpace,
    ) async throws -> URL {
        guard !isInUse(), splitting.insert(sessionDir.path).inserted else { throw SplitError.sessionInUse }
        defer { splitting.remove(sessionDir.path) }
        guard let audioURL = SessionManager.audioURL(in: sessionDir) else {
            throw SplitError.noAudio
        }
        let duration = try await assetDurationSeconds(audioURL)
        guard duration > 0 else { throw SplitError.audioDurationUnknown }
        guard splitTime >= minEdgeDistance,
              splitTime <= duration - minEdgeDistance else {
            throw SplitError.invalidTime(splitTime, duration)
        }

        let plan = try audioPlan(session: sessionDir, mixed: audioURL, duration: duration, splitTime: splitTime)
        try checkFreeSpace(plan, in: sessionDir, freeSpace: freeSpace)

        // 1. Cut every part into a hidden folder of the session (same volume,
        //    so the swap is a rename). The session is not touched yet.
        let staging = sessionDir.appendingPathComponent("\(stagingPrefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for cut in plan.cuts {
            let source = sessionDir.appendingPathComponent(cut.name)
            if let range = cut.first {
                try await self.cut(source, range, to: staging.appendingPathComponent("first-\(cut.name)"))
            }
            if let range = cut.second {
                try await self.cut(source, range, to: staging.appendingPathComponent("second-\(cut.name)"))
            }
        }
        // A job may have started on the meeting during the cut.
        guard !isInUse() else { throw SplitError.sessionInUse }

        // 2. Save: the new session first, then the swap in the original.
        let newSessionDir = SessionManager.newSession(sessionsDir: sessionsDir)
        do {
            try saveAudio(plan, staging: staging, original: sessionDir, second: newSessionDir, mixed: audioURL)
        } catch {
            try? FileManager.default.removeItem(at: newSessionDir)
            throw SplitError.saveFailed(error.localizedDescription)
        }

        // 3. Split the transcript and write each half to its session.
        splitTranscript(
            originalDir: sessionDir,
            newDir: newSessionDir,
            splitTime: splitTime,
            exportFormats: exportFormats
        )

        // 4. Update metadata on both sides (times, name, context).
        updateMetadata(
            originalDir: sessionDir,
            newDir: newSessionDir,
            splitTime: splitTime
        )

        let cutNames = plan.cuts.map(\.name).joined(separator: ", ")
        logger.info("Split session at \(splitTime, privacy: .public)s, cut \(cutNames, privacy: .public)")
        for dir in [sessionDir, newSessionDir] {
            SessionLogger(logPath: dir.appendingPathComponent("run.log"))
                .log("split at \(Int(splitTime)) s: cut \(cutNames)")
        }
        return newSessionDir
    }

    /// Move the cut parts in place. The original files move into the work
    /// folder of a `SessionFileTransaction`, so a failed step puts them back;
    /// they are deleted only when every step worked.
    private static func saveAudio(
        _ plan: AudioPlan,
        staging: URL,
        original: URL,
        second: URL,
        mixed: URL,
    ) throws {
        let fileManager = FileManager.default
        let mixedSecondName = mixed.pathExtension.lowercased() == "wav" ? "audio.wav" : "audio.m4a"
        for cut in plan.cuts where cut.second != nil {
            let name = cut.name == mixed.lastPathComponent ? mixedSecondName : cut.name
            try fileManager.moveItem(
                at: staging.appendingPathComponent("second-\(cut.name)"),
                to: second.appendingPathComponent(name),
            )
        }
        try plan.secondTiming?.write(to: second.appendingPathComponent("timing.json"))
        try SessionFileTransaction.run(in: original, ops: .live) { transaction in
            for cut in plan.cuts {
                let url = original.appendingPathComponent(cut.name)
                try transaction.move(url, to: transaction.work.appendingPathComponent(cut.name))
                if cut.first != nil {
                    try transaction.move(staging.appendingPathComponent("first-\(cut.name)"), to: url)
                }
            }
        }
    }

    // MARK: - Transcript

    /// Split a transcript string into `(original, new)`. Lines with
    /// `start < splitTime` stay in the original; the rest are shifted so
    /// the first surviving line starts at zero.
    ///
    /// Exposed `internal` for unit testing.
    static func partitionTranscript(
        _ transcript: String,
        at splitTime: TimeInterval
    ) -> (left: String, right: String) {
        let lines = TranscriptFormatter.parse(transcript)
        guard !lines.isEmpty else { return ("", "") }

        var leftSegments: [LabeledSegment] = []
        var rightSegments: [LabeledSegment] = []
        for line in lines {
            if line.start < splitTime {
                // Clamp the tail of a cross-boundary line so the original
                // transcript's end timestamp doesn't claim audio that no
                // longer exists there.
                let end = min(line.end, splitTime)
                leftSegments.append(LabeledSegment(
                    start: line.start,
                    end: end,
                    speaker: line.speaker,
                    text: line.text
                ))
            } else {
                rightSegments.append(LabeledSegment(
                    start: line.start - splitTime,
                    end: max(0, line.end - splitTime),
                    speaker: line.speaker,
                    text: line.text
                ))
            }
        }

        return (
            left: renderTranscript(leftSegments),
            right: renderTranscript(rightSegments)
        )
    }

    /// Rebuild a transcript string directly from labelled segments without
    /// merging or renumbering speakers (unlike `TranscriptFormatter.formatDual`,
    /// which merges consecutive same-speaker lines). Splitting must preserve
    /// existing lines and labels so the new session lines up with the original.
    private static func renderTranscript(_ segments: [LabeledSegment]) -> String {
        guard !segments.isEmpty else { return "" }
        return segments.map { seg in
            let start = TranscriptFormatter.formatTimestamp(seg.start)
            let end = TranscriptFormatter.formatTimestamp(seg.end)
            return "[\(start) -> \(end)] \(seg.speaker): \(seg.text)"
        }.joined(separator: "\n")
    }

    private static func splitTranscript(
        originalDir: URL,
        newDir: URL,
        splitTime: TimeInterval,
        exportFormats: [String]
    ) {
        let originalPath = originalDir.appendingPathComponent("transcript.txt")
        guard let text = try? String(contentsOf: originalPath, encoding: .utf8),
              !text.isEmpty else { return }

        // Read before the transcript changes: a fresh outline is cut, a stale
        // one is removed. An outline the user edited is cut also when stale,
        // and both halves stay stale: its times may be off.
        let outline = SessionOutline.load(folder: originalDir).flatMap { loaded -> SplitOutline? in
            guard loaded.status == .fresh || loaded.outline.isEdited else { return nil }
            return SplitOutline(outline: loaded.outline, isStale: loaded.isStale)
        }
        let (left, right) = partitionTranscript(text, at: splitTime)
        writeOrRemove(text: left, at: originalPath)
        splitSegments(originalDir: originalDir, newDir: newDir, splitTime: splitTime)
        // The previous version covers the whole recording; restoring it
        // after the split would undo the split for this half only.
        SessionManager.discardPrevious(.transcription, in: originalDir)
        if !right.isEmpty {
            let newPath = newDir.appendingPathComponent("transcript.txt")
            try? right.write(to: newPath, atomically: true, encoding: .utf8)
        }
        splitOutline(outline, originalDir: originalDir, newDir: newDir, splitTime: splitTime)
        // The subtitle files in the original folder cover the whole recording.
        // Both halves keep the speaker names of the recording (`carriedMetaKeys`).
        let names = SessionManager.speakerNames(originalDir)
        refreshSubtitles(in: originalDir, transcript: names.apply(to: left), exportFormats: exportFormats)
        refreshSubtitles(in: newDir, transcript: names.apply(to: right), exportFormats: exportFormats)
    }

    /// Split `segments.json` with the same rule as the transcript, so each
    /// half keeps the segments of its own lines.
    private static func splitSegments(originalDir: URL, newDir: URL, splitTime: TimeInterval) {
        let originalURL = originalDir.appendingPathComponent(SessionSegments.fileName)
        guard FileManager.default.fileExists(atPath: originalURL.path) else { return }
        // A file this version can't read can't be split: remove it rather
        // than leave segments of the whole recording in one half.
        let halves = SessionSegments.read(originalDir)?.partition(at: splitTime)
        writeOrRemove(text: (try? halves?.left?.encoded()) ?? "", at: originalURL)
        if let right = try? halves?.right?.encoded() {
            let url = newDir.appendingPathComponent(SessionSegments.fileName)
            try? right.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Give each half the topics, decisions and action items of its own time.
    /// The outline of the whole meeting must not stay in one half: it tells
    /// about the part that was cut off.
    private struct SplitOutline {
        let outline: SessionOutline
        let isStale: Bool
    }

    private static func splitOutline(
        _ split: SplitOutline?,
        originalDir: URL,
        newDir: URL,
        splitTime: TimeInterval
    ) {
        let url = originalDir.appendingPathComponent(SessionOutline.fileName)
        // Older outlines cover the whole recording too.
        let previousDir = SessionManager.previousDir(originalDir)
        for previous in [SessionOutline.fileName, SessionManager.replacedOutlineFile] {
            try? FileManager.default.removeItem(at: previousDir.appendingPathComponent(previous))
        }
        try? FileManager.default.removeItem(at: url)
        func hash(_ dir: URL) -> String {
            // A stale outline stays stale: no transcript has an empty hash.
            guard split?.isStale == false else { return "" }
            let data = try? Data(contentsOf: dir.appendingPathComponent(SessionFiles.transcriptFile))
            return data.map(SessionOutline.sha256) ?? ""
        }
        guard let halves = split?.outline.partition(
            at: splitTime,
            leftSHA256: hash(originalDir),
            rightSHA256: hash(newDir),
        ) else { return }
        try? halves.left?.jsonData().write(to: url, options: .atomic)
        try? halves.right?.jsonData()
            .write(to: newDir.appendingPathComponent(SessionOutline.fileName), options: .atomic)
    }

    /// Rebuild the subtitle files of one half from its new transcript. A half
    /// without a transcript keeps no subtitle file.
    private static func refreshSubtitles(in dir: URL, transcript: String, exportFormats: [String]) {
        let logger = SessionLogger(logPath: dir.appendingPathComponent("run.log"))
        let names = transcript.isEmpty ? [] : exportFormats
        for line in SubtitleExporter.export(transcript: transcript, to: dir, formatNames: names) {
            logger.log(line)
        }
    }

    private static func writeOrRemove(text: String, at url: URL) {
        if text.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Metadata

    /// Derived meta updates applied to both sides of a split.
    ///
    /// Exposed `internal` for unit testing.
    struct SplitMetaUpdate: Equatable {
        let originalStartedAt: Date?
        let originalEndedAt: Date?
        let newStartedAt: Date?
        let newEndedAt: Date?
        let newName: String
        let language: String?
    }

    /// Pure helper that derives the new meta values. All date math lives
    /// here so tests can pin it without poking AVFoundation.
    static func computeMetaUpdate(
        originalMeta: [String: Any],
        splitTime: TimeInterval
    ) -> SplitMetaUpdate {
        let startedAt = parseDate(originalMeta["startedAt"])
        let endedAt = parseDate(originalMeta["endedAt"])
        let language = originalMeta["language"] as? String

        let newStartedAt = startedAt.map { $0.addingTimeInterval(splitTime) }
        let newEndedAt = endedAt
        let originalEndedAt = startedAt.map { $0.addingTimeInterval(splitTime) } ?? endedAt

        let rawName = (originalMeta["name"] as? String) ?? ""
        let baseName = rawName.isEmpty ? "Untitled" : rawName
        let newName = "\(baseName) (Part 2)"

        return SplitMetaUpdate(
            originalStartedAt: startedAt,
            originalEndedAt: originalEndedAt,
            newStartedAt: newStartedAt,
            newEndedAt: newEndedAt,
            newName: newName,
            language: language
        )
    }

    private static func updateMetadata(
        originalDir: URL,
        newDir: URL,
        splitTime: TimeInterval
    ) {
        let originalMeta = SessionManager.readMeta(originalDir)
        let update = computeMetaUpdate(originalMeta: originalMeta, splitTime: splitTime)

        SessionManager.setRecordingTimes(
            originalDir,
            startedAt: update.originalStartedAt,
            endedAt: update.originalEndedAt
        )

        var newMeta = SessionManager.readMeta(newDir)
        for key in carriedMetaKeys {
            if let value = originalMeta[key] { newMeta[key] = value }
        }
        SessionManager.writeMeta(newDir, newMeta)
        SessionManager.setName(newDir, update.newName)
        SessionManager.setRecordingTimes(
            newDir,
            startedAt: update.newStartedAt,
            endedAt: update.newEndedAt
        )
    }

    // MARK: - Date parsing

    private static let isoFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt
    }()

    private static func parseDate(_ raw: Any?) -> Date? {
        guard let string = raw as? String, !string.isEmpty else { return nil }
        if let date = isoFormatter.date(from: string) { return date }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        return fallback.date(from: string)
    }
}
