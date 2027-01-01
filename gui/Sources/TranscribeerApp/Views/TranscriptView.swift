import SwiftUI
import TranscribeerCore
import TranscribeerSessions

/// Renders a parsed transcript as a stack of speaker rows with clickable
/// timestamps. Tapping a timestamp seeks the session's audio player.
///
/// Intended to replace the raw `Text(detail.transcript)` dump. The source of
/// truth is still the plain-text `transcript.txt` on disk — this view parses
/// on the fly so export and copy-paste stay compatible with older sessions.
struct TranscriptView: View {
    /// Either the cleaned disk transcript or the live preview.
    let lines: [TranscriptLine]

    /// Called when the user clicks a `[MM:SS]` badge. Receives the segment
    /// start time in seconds.
    let onSeek: (Double) -> Void

    /// Optional: when non-nil, the row containing this time gets the "now
    /// playing" highlight. Pass the audio player's current time.
    let playheadTime: Double?

    /// When true, shows a subtle placeholder row at the bottom to signal more
    /// text is arriving. Used during live transcription.
    let isStreaming: Bool

    /// The label used for the "other" participant (system audio). Rendered
    /// with a fixed distinct color so it doesn't collide with the hash-based
    /// palette used for diarized speakers.
    let otherLabel: String?

    /// Active find query. Empty when the find bar is closed. All occurrences
    /// are highlighted; the current match gets a stronger accent.
    var searchQuery: String = ""

    /// Array index of the line holding the current find match, and which
    /// occurrence within that line is active. Drives scroll + active accent.
    var activeLineIndex: Int?
    var activeOccurrence: Int?

    /// Bumped by the host on every find navigation so the view scrolls the
    /// current match into view.
    var searchToken: Int = 0

    /// Set by a click on an outline time: the view scrolls that line to
    /// the top. A new `token` scrolls again to the same line.
    var jump: TranscriptJump?

    /// Names the user gave to the speaker labels. Colors stay with the label.
    var speakerNames = SpeakerNames()
    /// People of the session, offered as names.
    var people: [String] = []
    /// Called with a label and its new name (`nil` removes it). `nil` when
    /// speakers can't be renamed (the live preview).
    var onRenameSpeaker: ((String, String?) -> Void)?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        TranscriptRow(
                            line: line,
                            isActive: isActive(line),
                            onSeek: onSeek,
                            otherLabel: otherLabel,
                            timeWidth: timeWidth,
                            searchQuery: searchQuery,
                            activeOccurrence: index == activeLineIndex ? activeOccurrence : nil,
                            speakerName: speakerNames.byLabel[line.speaker],
                            people: people,
                            onRenameSpeaker: onRenameSpeaker
                        )
                        .id(line.id)
                    }

                    if isStreaming {
                        streamingIndicator
                    }
                }
                .padding(.bottom, 16)
                .pageColumn()
            }
            .onChange(of: lines.count) { _, _ in
                guard isStreaming, let last = lines.last else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .onAppear {
                // Opened from a History result: the match may be far down, and
                // `onChange` does not fire for the initial value. Wait one
                // tick so the lazy stack has laid out its rows.
                DispatchQueue.main.async {
                    scrollToActiveMatch(proxy)
                    scrollToJump(proxy)
                }
            }
            .onChange(of: jump) { _, _ in scrollToJump(proxy) }
            .onChange(of: searchToken) { _, _ in scrollToActiveMatch(proxy) }
            .onChange(of: activeLineIndex) { _, _ in scrollToActiveMatch(proxy) }
        }
    }

    /// One width for all rows. Times from one hour on are longer.
    private var timeWidth: CGFloat { (lines.last?.start ?? 0) >= 3600 ? 64 : 46 }

    private func scrollToActiveMatch(_ proxy: ScrollViewProxy) {
        guard let activeLineIndex, lines.indices.contains(activeLineIndex) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(lines[activeLineIndex].id, anchor: .center)
        }
    }

    private func scrollToJump(_ proxy: ScrollViewProxy) {
        guard let jump else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(jump.lineID, anchor: .top)
        }
    }

    private func isActive(_ line: TranscriptLine) -> Bool {
        guard let playheadTime else { return false }
        return playheadTime >= line.start && playheadTime < line.end
    }

    private var streamingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Transcribing…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }
}

/// A line of the transcript to scroll to. `token` changes on each request.
struct TranscriptJump: Equatable {
    let lineID: Int
    let token: Int

    init(lineID: Int, token: Int) {
        self.lineID = lineID
        self.token = token
    }

    /// The line that holds `seconds` (the last one that starts at or
    /// before it, else the first), with a token after `previous`. `nil`
    /// for no lines.
    init?(seconds: Int, in lines: [TranscriptLine], after previous: Self?) {
        let time = Double(seconds)
        guard let line = lines.last(where: { $0.start <= time }) ?? lines.first else { return nil }
        self.init(lineID: line.id, token: (previous?.token ?? 0) + 1)
    }
}

// MARK: - Row

private struct TranscriptRow: View {
    let line: TranscriptLine
    let isActive: Bool
    let onSeek: (Double) -> Void
    let otherLabel: String?
    let timeWidth: CGFloat
    let searchQuery: String
    /// Non-nil only when this row holds the current find match; identifies
    /// which occurrence within the line's text gets the active accent.
    let activeOccurrence: Int?
    /// The name of `line.speaker`, if the user gave one.
    let speakerName: String?
    let people: [String]
    let onRenameSpeaker: ((String, String?) -> Void)?

    @State private var isRenaming = false

    private var isRTL: Bool { TextDirection.paragraphDirection(line.text) == .rightToLeft }

    /// What the row shows for the speaker: the name, else the label.
    private var shownSpeaker: String { speakerName ?? line.speaker }

    /// Link target of the speaker label. Only this row reads it.
    private static let renameURL = URL(string: "transcribeer-speaker:rename")

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button {
                onSeek(line.start)
            } label: {
                Text(formatTimestamp(line.start))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.tint)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .frame(width: timeWidth, alignment: .leading)
            .help("Jump to \(formatTimestamp(line.start))")

            Text(speech)
                .font(.system(size: PageStyle.textSize))
                .lineSpacing(PageStyle.lineSpacing)
                // `.leading` is the right edge when the layout direction is RTL.
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                // The speaker label is a link; its color is the speaker's.
                .tint(speakerColor(for: line.speaker))
                .environment(\.openURL, OpenURLAction { url in
                    guard url == Self.renameURL else { return .systemAction }
                    isRenaming = true
                    return .handled
                })
                .popover(isPresented: $isRenaming, arrowEdge: .bottom) { renamePopover }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isActive ? Color.accentColor.opacity(0.12) : Color.clear),
        )
        .animation(.easeInOut(duration: 0.15), value: isActive)
        .contextMenu {
            if onRenameSpeaker != nil {
                Button("Name “\(line.speaker)”…") { isRenaming = true }
            }
        }
        .accessibilityAction(named: "Name \(line.speaker)") {
            if onRenameSpeaker != nil { isRenaming = true }
        }
    }

    private var renamePopover: some View {
        SpeakerRenamePopover(
            label: line.speaker,
            currentName: speakerName,
            people: people,
            onSave: { name in
                isRenaming = false
                onRenameSpeaker?(line.speaker, name)
            },
            onCancel: { isRenaming = false },
        )
    }

    /// "Speaker: text" as one paragraph, see `ParagraphDirectionMarks.speakerPrefix`.
    private var speech: AttributedString {
        let direction: LayoutDirection = isRTL ? .rightToLeft : .leftToRight
        let prefix = ParagraphDirectionMarks.speakerPrefix(shownSpeaker, text: line.text, direction: direction)
        // Without ": ", which is not part of the link that renames the speaker.
        var speaker = AttributedString(String(prefix.dropLast(2)))
        speaker.font = .system(size: PageStyle.textSize, weight: .semibold)
        speaker.foregroundColor = speakerColor(for: line.speaker)
        if onRenameSpeaker != nil, let url = Self.renameURL {
            speaker.link = url
        }
        var colon = AttributedString(": ")
        colon.font = .system(size: PageStyle.textSize, weight: .semibold)
        colon.foregroundColor = speakerColor(for: line.speaker)
        return speaker + colon
            + TextMatcher.highlighted(text: line.text, query: searchQuery, activeOccurrence: activeOccurrence)
    }

    private func formatTimestamp(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Stable speaker → color mapping. `Speaker 1`, `Speaker 2`, ... get
    /// distinct accents; `???` (unknown) stays muted; the configured
    /// `otherLabel` (e.g. "Them") gets a fixed distinct color.
    ///
    /// Uses a deterministic djb2 hash over unicode scalars rather than
    /// `String.hashValue` — Swift seeds its hasher per process, so
    /// `hashValue` produces different numbers each launch and would flip
    /// speaker colors between app runs.
    private func speakerColor(for speaker: String) -> Color {
        guard speaker != "???" else { return .secondary }
        if let otherLabel, speaker == otherLabel {
            return .brown
        }
        let palette: [Color] = [.blue, .purple, .orange, .pink, .indigo, .green]
        return palette[Self.stableHash(speaker) % palette.count]
    }

    /// djb2: deterministic across launches. UInt so arithmetic wraps cleanly
    /// without overflow.
    private static func stableHash(_ string: String) -> Int {
        var hash: UInt = 5381
        for scalar in string.unicodeScalars {
            hash = hash &* 33 &+ UInt(scalar.value)
        }
        return Int(hash & UInt(Int.max))
    }
}

// MARK: - Text direction

/// Right-to-left script detection for transcript and summary rendering.
///
/// WhisperKit / LLMs emit text with native scripts (Hebrew, Arabic, etc.)
/// but no directionality metadata. SwiftUI's `Text` renders individual
/// glyphs correctly, but paragraph alignment, list markers and line
/// wrapping only flip when the surrounding `layoutDirection` is RTL —
/// otherwise a Hebrew sentence reads as if glued together backwards.
///
/// `paragraphDirection`: the dominant script decides. The transcript uses it
/// for each line, so an English line with one Hebrew word stays LTR.
/// `SummaryBlocks` decides for each block of a summary.
enum TextDirection {
    /// Natural direction of one paragraph: the script with more letters wins.
    ///
    /// A Hebrew paragraph with a few English product names is RTL. An English
    /// paragraph with one Hebrew word is LTR. On a tie the first letter
    /// decides. Text without letters (numbers, punctuation) is LTR.
    static func paragraphDirection(_ text: String) -> LayoutDirection {
        var rtl = 0
        var ltr = 0
        var firstStrong: LayoutDirection?
        for character in text where character.isLetter {
            let isRTLLetter = character.unicodeScalars.contains { isRightToLeft($0.value) }
            if isRTLLetter { rtl += 1 } else { ltr += 1 }
            if firstStrong == nil { firstStrong = isRTLLetter ? .rightToLeft : .leftToRight }
        }
        if rtl != ltr { return rtl > ltr ? .rightToLeft : .leftToRight }
        return firstStrong ?? .leftToRight
    }

    private static func isRightToLeft(_ value: UInt32) -> Bool {
        (0x0590...0x08FF).contains(value)
            || (0xFB1D...0xFDFF).contains(value)
            || (0xFE70...0xFEFF).contains(value)
    }

    /// Whether the first letter of `text` is right-to-left.
    static func startsRightToLeft(_ text: String) -> Bool {
        text.first(where: \.isLetter)?.unicodeScalars.contains { isRightToLeft($0.value) } ?? false
    }

    /// Share of the letters in `text` that are right-to-left, from 0 to 1.
    static func rightToLeftShare(_ text: String) -> Double {
        var rtl = 0
        var letters = 0
        for character in text where character.isLetter {
            letters += 1
            if character.unicodeScalars.contains(where: { isRightToLeft($0.value) }) { rtl += 1 }
        }
        return letters == 0 ? 0 : Double(rtl) / Double(letters)
    }
}
