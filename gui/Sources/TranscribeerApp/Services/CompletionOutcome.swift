import Foundation

/// What a finished recording produced. Drives the menu status and the
/// "done" notification, so neither claims a summary that does not exist.
enum CompletionOutcome: Equatable, Sendable {
    /// Saved without transcription ("record-only" mode or "Just Save").
    case recordingSaved
    /// Transcribed; no summary was asked for, or the summary was cancelled.
    case transcriptReady
    case summaryReady
    /// Transcribed, but the summary failed. The failure is on the session.
    case summaryFailed

    /// Max characters of the `description.txt` line in the notification body.
    static let descriptionLimit = 120

    var title: String {
        switch self {
        case .recordingSaved: "Recording saved"
        case .transcriptReady: "Transcript ready"
        case .summaryReady: "Summary ready"
        case .summaryFailed: "Transcript ready, summary failed"
        }
    }

    var isFailure: Bool {
        self == .summaryFailed
    }

    /// Notification body: the session name, then the first non-empty line of
    /// the description, cut to `descriptionLimit` characters. `Character`
    /// counts grapheme clusters, so the cut never splits a Hebrew letter from
    /// its points or an emoji from its modifiers.
    static func notificationBody(sessionName: String, description: String?) -> String {
        guard let line = firstLine(of: description) else { return sessionName }
        let cut = line.count > descriptionLimit
            ? String(line.prefix(descriptionLimit - 1)) + "…"
            : line
        return sessionName + "\n" + cut
    }

    private static func firstLine(of text: String?) -> String? {
        guard let text else { return nil }
        return text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}
