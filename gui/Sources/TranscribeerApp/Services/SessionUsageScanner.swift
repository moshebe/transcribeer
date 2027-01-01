import Foundation
import TranscribeerSessions

/// A usage record from a session folder, with the time its run finished.
struct DatedUsageRecord: Equatable, Sendable {
    let completedAt: Date
    let record: UsageRecord
}

/// Reads the usage records saved in the session folders: the current
/// `transcription_meta` and `summarization_meta` in `meta.json`, and the
/// previous version of each in `previous/`. The Usage page uses them for the
/// time before the running record (`UsageLedger`) started.
///
/// A folder is read again only when `meta.json` or a `previous/` record
/// changed, so a refresh of 1,000 meetings costs a few `stat` calls for each.
/// Safe to use from any thread.
final class SessionUsageScanner: @unchecked Sendable {
    static let shared = SessionUsageScanner()

    private struct Entry {
        let stamp: [SessionFolderStamp.File?]
        let records: [DatedUsageRecord]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// Every record in `sessionsDir`. Changed folders are read in parallel.
    func records(sessionsDir: String) -> [DatedUsageRecord] {
        let root = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        let dirs = SessionFolders.list(root)
        var result = [[DatedUsageRecord]](repeating: [], count: dirs.count)
        var misses: [(index: Int, stamp: [SessionFolderStamp.File?])] = []
        for (index, dir) in dirs.enumerated() {
            let stamp = Self.stamp(of: dir)
            if let entry = lock.withLock({ entries[dir.path] }), entry.stamp == stamp {
                result[index] = entry.records
            } else {
                misses.append((index, stamp))
            }
        }

        let resultLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: misses.count) { item in
            let (index, stamp) = misses[item]
            let records = Self.read(dirs[index])
            resultLock.withLock { result[index] = records }
            lock.withLock { entries[dirs[index].path] = Entry(stamp: stamp, records: records) }
        }
        let kept = Set(dirs.map(\.path))
        lock.withLock { entries = entries.filter { kept.contains($0.key) } }
        return result.flatMap(\.self)
    }

    /// The records of one session folder. The earliest transcription known
    /// counts as the meeting. A record found both in `meta.json` and in
    /// `previous/` (a restore, or a speaker fix that kept the record) counts once.
    static func read(_ dir: URL, calendar: Calendar = UsageMonth.calendar) -> [DatedUsageRecord] {
        let meta = SessionManager.readMeta(dir)
        var found: [(PipelineUsage, UsageRecord.Stage)] = []
        for (stage, key, previous) in [
            (UsageRecord.Stage.transcription, "transcription_meta", PipelineStage.transcription),
            (.summary, "summarization_meta", .summarization),
            (.outline, SessionManager.outlineUsageKey, .summarization),
        ] {
            let stored = SessionManager.readStageMeta(previous, in: dir)
            for source in [meta[key], stored[key]] {
                guard let dict = source as? [String: Any], let usage = PipelineUsage(dict: dict) else { continue }
                if !found.contains(where: { $0.1 == stage && $0.0.completedAt == usage.completedAt }) {
                    found.append((usage, stage))
                }
            }
        }
        let firstTranscription = found.filter { $0.1 == .transcription }.map(\.0.completedAt).min()
        return found.map { usage, stage in
            DatedUsageRecord(
                completedAt: usage.completedAt,
                record: UsageRecord(
                    usage,
                    stage: stage,
                    isNewMeeting: stage == .transcription && usage.completedAt == firstTranscription,
                    calendar: calendar,
                ),
            )
        }
    }

    private static func stamp(of dir: URL) -> [SessionFolderStamp.File?] {
        let previous = SessionManager.previousDir(dir)
        return [
            SessionFolders.fileStamp(dir.appendingPathComponent(SessionFiles.metaFile).path),
            SessionFolders.fileStamp(previous.appendingPathComponent("transcription.json").path),
            SessionFolders.fileStamp(previous.appendingPathComponent("summarization.json").path),
        ]
    }
}
