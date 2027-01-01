import CryptoKit
import Foundation
import os.log
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "speaker-separation")

/// The planned work of a job after its transcript is saved: separate the
/// speakers (unless `separated`), then, when `summarize`, the summary.
/// Saved as `pending-speakers.json` in the session folder, in the same step
/// as the transcript, so a quit or a crash forgets neither. The next start
/// queues the work again (`PipelineRunner.resumePendingSpeakerSeparations`).
/// Without voice separation the file holds only the planned summary
/// (`separated` is `true`); the name of the file is older than that.
///
/// Each step removes its part in the same transaction as its result: the
/// separated transcript marks the separation done, and `summary.md` removes
/// the summary (`PipelineRunner.commitSummary`). A failed, skipped or stopped summary
/// removes its part too; only a quit or a crash leaves it.
///
/// The file belongs to one transcript (`transcriptSHA256`). When the
/// transcript on disk is another one, the file is old and is removed.
struct PendingSpeakerSeparation: Codable, Equatable {
    static let fileName = "pending-speakers.json"

    /// SHA-256 of the `transcript.txt` the work is for.
    var transcriptSHA256: String
    /// A summary is planned after the separation.
    var summarize: Bool
    /// Prompt profile of the planned summary; `nil` is the default prompt.
    var promptProfile: String?
    /// Speaker names of the transcript that the new one replaced (now the
    /// previous version), when there was one. They carry to the separated labels.
    var namesBefore: [String: String]?
    /// Speaker names saved with the new transcript. A change means the user
    /// named a speaker while the separation waited.
    var namesSaved: [String: String]
    /// The speakers are done (or could not be separated): only the summary is left.
    var separated = false

    enum CodingKeys: String, CodingKey {
        case transcriptSHA256 = "transcript_sha256"
        case summarize
        case promptProfile = "prompt_profile"
        case namesBefore = "names_before"
        case namesSaved = "names_saved"
        case separated
    }

    /// What is left once the planned summary is settled (saved, failed or
    /// stopped): the separation, when it did not run yet; else nothing.
    var withoutSummary: Self? {
        guard !separated else { return nil }
        var left = self
        left.summarize = false
        return left
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // JSON from JSONEncoder is always UTF-8.
        return String(bytes: try encoder.encode(self), encoding: .utf8) ?? "{}"
    }

    /// `true` when `transcript` is the text this work is for.
    func belongs(to transcript: String) -> Bool {
        Self.digest(transcript) == transcriptSHA256
    }

    // MARK: - Files

    static func url(in session: URL) -> URL {
        session.appendingPathComponent(fileName)
    }

    static func read(_ session: URL) -> Self? {
        guard let data = try? Data(contentsOf: url(in: session)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func remove(from session: URL) {
        let url = url(in: session)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            logger.error("pending speakers remove failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// The work left for `session`, when it still belongs to its transcript.
    /// A file that can't be read or belongs to another transcript is removed.
    static func current(in session: URL) -> Self? {
        guard FileManager.default.fileExists(atPath: url(in: session).path) else { return nil }
        let transcript = try? String(
            contentsOf: session.appendingPathComponent(SessionFiles.transcriptFile),
            encoding: .utf8,
        )
        guard let pending = read(session), let transcript, pending.belongs(to: transcript) else {
            logger.info("old pending speakers file removed session=\(session.lastPathComponent, privacy: .public)")
            remove(from: session)
            return nil
        }
        return pending
    }

    /// The planned summary is settled (saved elsewhere, failed or stopped by
    /// the user): remove it from the file, and the file when nothing is left.
    static func settleSummary(in session: URL) {
        guard let pending = read(session), pending.summarize else { return }
        guard let left = pending.withoutSummary else {
            remove(from: session)
            return
        }
        do {
            try left.encoded().write(to: url(in: session), atomically: true, encoding: .utf8)
        } catch {
            logger.error("pending speakers write failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Session folders under `sessionsDir` that have the file. Reads no
    /// file: one check per folder.
    static func sessions(in sessionsDir: String) -> [URL] {
        let dir = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles,
        )) ?? []
        return contents
            .filter { FileManager.default.fileExists(atPath: url(in: $0).path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
