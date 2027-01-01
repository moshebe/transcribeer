import Foundation

/// Names the user gave to the speaker labels of a transcript ("Speaker 0" →
/// "Dana"), saved in `meta.json` under `speaker_names`.
///
/// `transcript.txt` keeps its labels. Everything that shows or sends the
/// transcript (the page, copy, search, exports, the MCP server and the text
/// the summary gets) applies the names with `apply(to:)`. Two labels can have
/// the same name.
public struct SpeakerNames: Equatable, Sendable {
    public static let metaKey = "speaker_names"
    /// Longest name, in characters.
    public static let maxLength = 60

    /// Label → name. Never holds an empty name.
    public private(set) var byLabel: [String: String]

    public init(_ byLabel: [String: String] = [:]) {
        var clean: [String: String] = [:]
        for (label, name) in byLabel {
            if let name = Self.clean(name), label != name { clean[label] = name }
        }
        self.byLabel = clean
    }

    /// The names in `meta`. Values that are not text are ignored.
    public init(meta: [String: Any]) {
        let raw = meta[Self.metaKey] as? [String: Any] ?? [:]
        self.init(raw.compactMapValues { $0 as? String })
    }

    /// The names saved in the `meta.json` of `dir`.
    public static func read(_ dir: URL) -> Self {
        Self(meta: SessionFiles.readMeta(dir))
    }

    public var isEmpty: Bool { byLabel.isEmpty }

    /// The name of `label`, or the label itself when it has none.
    public func name(for label: String) -> String {
        byLabel[label] ?? label
    }

    /// Give `label` a name; `nil` or an empty name removes it.
    public mutating func set(_ name: String?, for label: String) {
        if let name = name.flatMap(Self.clean), name != label {
            byLabel[label] = name
        } else {
            byLabel.removeValue(forKey: label)
        }
    }

    /// The value for `meta.json`, or `nil` when there is no name.
    public var metaValue: [String: String]? {
        byLabel.isEmpty ? nil : byLabel
    }

    /// A name as it can be saved: one line, no colon (the transcript format
    /// ends the label at the first colon), at most `maxLength` characters.
    /// `nil` when nothing is left.
    public static func clean(_ name: String) -> String? {
        let oneLine = name.components(separatedBy: .newlines).joined(separator: " ")
        let noColon = oneLine.replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
        let collapsed = noColon.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let trimmed = String(collapsed.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - A new transcript of the same recording

    /// Smallest share of speaking time that an old and a new label must have
    /// in common, seen from both, to be the same voice.
    static let sameVoiceShare = 0.6

    /// The names for `new`, another labelling of the recording that `old` is from.
    ///
    /// "You" and "Them" mean the same in both, so their names stay. The
    /// numbers of separated voices do not: each run gives them again, so
    /// "Speaker 0" can be another person. Such a name goes to the new label
    /// that speaks at the same time, and is dropped when none clearly does.
    /// A missing name is easy to add; a wrong one puts words in a person's mouth.
    public func carried(from old: [TranscriptLine], to new: [TranscriptLine]) -> Self {
        let newLabels = Set(new.map(\.speaker))
        var result: [String: String] = [:]
        for (label, name) in byLabel {
            if !Self.isSeparatedVoice(label) {
                if newLabels.contains(label) { result[label] = name }
            } else if let match = Self.sameVoice(as: label, old: old, new: new) {
                result[match] = name
            }
        }
        return Self(result)
    }

    /// "Speaker", "Speaker 0", "Speaker 1", …
    private static func isSeparatedVoice(_ label: String) -> Bool {
        label == "Speaker" || label.hasPrefix("Speaker ")
    }

    private static func sameVoice(as label: String, old: [TranscriptLine], new: [TranscriptLine]) -> String? {
        let mine = old.filter { $0.speaker == label }
        let myTime = mine.reduce(0) { $0 + duration($1) }
        guard myTime > 0 else { return nil }
        for (candidate, lines) in Dictionary(grouping: new, by: \.speaker) where isSeparatedVoice(candidate) {
            let time = lines.reduce(0) { $0 + duration($1) }
            let common = mine.reduce(0) { sum, line in
                sum + lines.reduce(0) { $0 + max(0, min(line.end, $1.end) - max(line.start, $1.start)) }
            }
            if time > 0, common / myTime >= sameVoiceShare, common / time >= sameVoiceShare { return candidate }
        }
        return nil
    }

    private static func duration(_ line: TranscriptLine) -> Double {
        max(0, line.end - line.start)
    }

    // MARK: - Apply

    /// `lines` with each speaker label replaced by its name.
    public func apply(to lines: [TranscriptLine]) -> [TranscriptLine] {
        guard !isEmpty else { return lines }
        return lines.map { line in
            TranscriptLine(
                id: line.id, start: line.start, end: line.end, speaker: name(for: line.speaker), text: line.text,
            )
        }
    }

    /// `transcript` (the `transcript.txt` format) with each speaker label
    /// replaced by its name. Other lines and the text stay as they are.
    public func apply(to transcript: String) -> String {
        guard !isEmpty, !transcript.isEmpty else { return transcript }
        return transcript.components(separatedBy: "\n").map(renamed).joined(separator: "\n")
    }

    private static let header: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(\s*\[\d+(?::\d{2}){1,2} -> \d+(?::\d{2}){1,2}\]\s+)([^:]+?)(\s*:)"#,
    )

    private func renamed(_ line: String) -> String {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = Self.header?.firstMatch(in: line, range: range),
              let labelRange = Range(match.range(at: 2), in: line)
        else { return line }
        let label = String(line[labelRange]).trimmingCharacters(in: .whitespaces)
        guard let name = byLabel[label] else { return line }
        return line.replacingCharacters(in: labelRange, with: name)
    }
}
