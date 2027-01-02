import Foundation
import TranscribeerSessions

/// Builds the documents that Copy, Share and Export as PDF write.
enum ShareContent {
    /// What a transcript copy holds.
    enum TranscriptStyle {
        case withTimes, withoutTimes
    }

    static func summary(_ markdown: String, header: ShareDocument.Header? = nil) -> ShareDocument {
        ShareMarkdownParser.document(markdown, header: header)
    }

    /// One paragraph for each line: "[00:12] Speaker: text", in the direction of
    /// the text. A speaker name in the other script is isolated, so it does not
    /// change the order of the words next to it.
    static func transcript(
        _ lines: [TranscriptLine], style: TranscriptStyle = .withTimes, header: ShareDocument.Header? = nil,
    ) -> ShareDocument {
        let blocks = lines.map { line -> ShareBlock in
            let text = ShareDocument.removingMarks(line.text)
            let speaker = ShareDocument.removingMarks(line.speaker)
            let direction = TextDirection.paragraphDirection(text)
            var runs: [ShareRun] = []
            if style == .withTimes {
                runs.append(ShareRun(text: "[\(TranscriptParser.formatTimestamp(line.start))] ", style: .secondary))
            }
            if !speaker.isEmpty {
                let isOtherScript = speaker.contains(where: \.isLetter)
                    && TextDirection.startsRightToLeft(speaker) != (direction == .rightToLeft)
                runs.append(ShareRun(text: speaker, style: isOtherScript ? [.bold, .isolated] : .bold))
                runs.append(ShareRun(text: ": ", style: .bold))
            }
            runs.append(ShareRun(text: text))
            return .paragraph(ShareText(runs: runs, direction: direction))
        }
        return ShareDocument(header: header, blocks: blocks)
    }

    /// Title, then "date · duration", then the people, for a PDF or a share.
    /// People are names only: an email address stays out of a shared page.
    static func header(title: String, date: String, duration: String, people: [String]) -> ShareDocument.Header {
        let cleanTitle = ShareDocument.removingMarks(title).trimmingCharacters(in: .whitespacesAndNewlines)
        var lines: [String] = []
        let when = [date, duration].filter { !$0.isEmpty }.joined(separator: " · ")
        if !when.isEmpty { lines.append(when) }
        let names = people.filter { !$0.contains("@") }
        if !names.isEmpty { lines.append(names.joined(separator: ", ")) }
        return ShareDocument.Header(title: cleanTitle.isEmpty ? "Meeting" : cleanTitle, lines: lines)
    }

    /// The header of the session at `folder`, with the people of its `meta.json`.
    static func header(for detail: SessionDetail, folder: URL) -> ShareDocument.Header {
        header(
            title: detail.name,
            date: detail.date,
            duration: detail.duration,
            people: SessionFiles.people(
                from: SessionFiles.readMeta(folder),
                book: PeopleDirectory.shared.book(for: folder),
            ),
        )
    }
}
