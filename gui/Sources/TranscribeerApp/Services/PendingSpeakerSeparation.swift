import CryptoKit
import Foundation
import os.log
import TranscribeerSessions

private let logger = Logger(subsystem: "com.transcribeer", category: "speaker-separation")

/// Work that is left after a transcript was saved with one label for the
/// microphone: separate the speakers, then, when `summarize`, the summary.
/// Saved as `pending-speakers.json` in the session folder, in the same step
/// as the transcript, so a quit or a crash forgets neither. The next start
/// queues the work again (`PipelineRunner.resumePendingSpeakerSeparations`).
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
