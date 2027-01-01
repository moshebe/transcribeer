import Foundation

/// Cleans an event description into an agenda that is safe to store, show
/// and send to a summary model.
///
/// Calendar descriptions mix the agenda with text the conference tool adds:
/// join links, dial-in numbers, meeting IDs and passcodes. Those say nothing
/// about the meeting, and passcodes must not leave the Mac. Email addresses
/// are removed too. The text stays untrusted (other people wrote it):
/// `SummaryContext` puts it in a delimited block as data.
enum CalendarAgenda {
    /// Longest agenda kept, in characters. A long description is mostly
    /// boilerplate or pasted documents; the start holds the agenda.
    static let maxLength = 1_500

    static func clean(_ raw: String?, maxLength: Int = maxLength) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var text = plainText(raw)
        text = removeConferenceBlocks(text)
        let lines = text
            .components(separatedBy: .newlines)
            .compactMap(cleanLine)
        let joined = collapseBlankLines(lines).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        return truncated(joined, to: maxLength)
    }

    /// A room or an address. A location that is only a join link gives `nil`.
    static func cleanLocation(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = clean(raw, maxLength: 200)?
            .components(separatedBy: .newlines)
            .joined(separator: ", ")
        return cleaned?.isEmpty == false ? cleaned : nil
    }

    // MARK: - HTML

    /// Google Calendar stores descriptions as simple HTML.
    static func plainText(_ raw: String) -> String {
        var text = raw
        for tag in ["<br>", "<br/>", "<br />", "</p>", "</li>", "</div>", "<li>"] {
            text = text.replacingOccurrences(of: tag, with: tag == "<li>" ? "\n- " : "\n", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = [
            "&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&amp;": "&",
        ]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value, options: .caseInsensitive)
        }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: - Conference text

    /// Google Meet puts its join block between two `-::~:~::~` lines.
    private static func removeConferenceBlocks(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"-::~[:~]*::-[\s\S]*?-::~[:~]*::-"#,
            with: "\n",
            options: .regularExpression,
        )
    }

    /// Lines that contain one of these (lowercased) are conference boilerplate.
    private static let boilerplate = [
        "join with google meet", "join by phone", "more phone numbers", "learn more about meet",
        "join zoom meeting", "one tap mobile", "dial by your location", "find your local number",
        "meeting id", "passcode", "password:", "pin:", "join on your computer", "click here to join",
        "microsoft teams meeting", "join the meeting now", "download teams", "join on the web",
        "meeting options", "need help?", "system reference", "do not edit this section",
        "join by sip", "join by h.323", "join with a video conferencing device", "or call in",
        "invitation from google calendar", "you are receiving this email", "forwarding this invitation",
        "reply for ", "view all guest info", "invitation from", "to stop receiving",
        // Hebrew invitations.
        "קוד גישה", "קוד סודי", "סיסמה:", "מזהה פגישה", "מזהה הפגישה", "הצטרפות לפגישה", "הצטרפות באמצעות",
        "להצטרפות לפגישה", "מספרי טלפון נוספים",
    ]

    private static let urlPattern = #"(?i)\b(?:https?://|www\.|[a-z0-9-]+\.(?:zoom\.us|webex\.com)/)\S+"#
    private static let bareMeetPattern = #"(?i)\bmeet\.google\.com/\S+"#
    private static let emailPattern = #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
    /// Seven or more digits with the separators phone numbers use (`+1 646-558-8656,,123#`).
    private static let phonePattern = #"\+?\(?\d[\d\s().,#*/-]{5,}\d#?"#

    /// `nil` drops the line. An empty string keeps a paragraph break.
    private static func cleanLine(_ line: String) -> String? {
        let lower = line.lowercased()
        if boilerplate.contains(where: lower.contains) { return nil }
        var cleaned = line
        for pattern in [urlPattern, bareMeetPattern] {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        cleaned = removePhoneNumbers(cleaned)
        // A dial-in or link line leaves a label such as "US" or "Join:".
        let lostNumberOrLink = cleaned != line
        cleaned = cleaned.replacingOccurrences(of: emailPattern, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return line.trimmingCharacters(in: .whitespaces).isEmpty ? "" : nil }
        // A line left with only punctuation or a separator was all links or numbers.
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        if lostNumberOrLink, trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count <= 2 {
            return nil
        }
        return trimmed
    }

    private static let phoneRegex = try? NSRegularExpression(pattern: phonePattern)
    private static let dateRegex = try? NSRegularExpression(
        pattern: #"^\d{1,4}[./-]\d{1,2}[./-]\d{1,4}$"#,
    )

    /// Removes runs of 7 or more digits. Dates (`2026-11-02`, `2.11.2026`) stay.
    static func removePhoneNumbers(_ line: String) -> String {
        guard let phoneRegex else { return line }
        let range = NSRange(line.startIndex..., in: line)
        var result = line
        for match in phoneRegex.matches(in: line, range: range).reversed() {
            guard let swiftRange = Range(match.range, in: line) else { continue }
            let candidate = line[swiftRange].trimmingCharacters(in: .whitespaces)
            let digits = candidate.filter(\.isNumber).count
            let candidateRange = NSRange(candidate.startIndex..., in: candidate)
            let isDate = dateRegex?.firstMatch(in: candidate, range: candidateRange) != nil
            guard digits >= 7, !isDate, let target = Range(match.range, in: result) else { continue }
            result.replaceSubrange(target, with: " ")
        }
        return result
    }

    private static func collapseBlankLines(_ lines: [String]) -> String {
        var result: [String] = []
        for line in lines where !(line.isEmpty && (result.last?.isEmpty ?? true)) {
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    private static func truncated(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit)
        let cut = head.lastIndex(where: \.isWhitespace) ?? head.endIndex
        return String(head[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
