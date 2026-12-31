import Foundation

extension SessionManager {
    /// How long every capture file of a session must stay unchanged before
    /// launch code may treat the session as finished or interrupted.
    ///
    /// A live recording writes its CAFs every few milliseconds, and a running
    /// mix writes its partial output continuously. A crashed or killed writer
    /// stops changing them. Another app instance (for example a dev build on
    /// the same sessions folder) must never recover, trash or compact a
    /// session that is still being written.
    static let captureQuietPeriod: TimeInterval = 120

    /// Pure rule: true when any of `lastModified` is less than `quietPeriod`
    /// before `now`. A date in the future (clock change) also counts as live.
    static func isCaptureBeingWritten(
        lastModified: [Date],
        now: Date,
        quietPeriod: TimeInterval = captureQuietPeriod,
    ) -> Bool {
        lastModified.contains { now.timeIntervalSince($0) < quietPeriod }
    }

    /// True when a capture file in `sessionDir` (`audio.*.caf` or the partial
    /// mix) was written less than `captureQuietPeriod` before `now`.
    static func isCaptureBeingWritten(in sessionDir: URL, now: Date = Date()) -> Bool {
        isCaptureBeingWritten(lastModified: captureFileModificationDates(in: sessionDir), now: now)
    }

    /// Modification dates of the files a recording or a mix writes to:
    /// every `audio.*.caf` and `RecordingRecovery.partialMixName`.
    static func captureFileModificationDates(in sessionDir: URL) -> [Date] {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: sessionDir.path) else { return [] }
        return names
            .filter { ($0.hasPrefix("audio.") && $0.hasSuffix(".caf")) || $0 == RecordingRecovery.partialMixName }
            .compactMap { name in
                let path = sessionDir.appendingPathComponent(name).path
                return (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            }
    }
}
