import AppKit
import SwiftUI
import TranscribeerCore
import TranscribeerSessions

// MARK: - SessionDetailView: transcript helpers + export

extension SessionDetailView {
    /// The on-disk summary — the canonical store. It stays on screen while a
    /// new one is generated, and is replaced only when that run succeeds.
    /// Only a session with no summary yet shows the LLM stream as it arrives.
    var summaryText: String {
        isStreamingSummary ? runner.liveSummary(for: session.path) : detail.summary
    }

    var isStreamingSummary: Bool {
        isSummarizingThisSession && detail.summary.isEmpty
    }

    /// Live segments replace the view only while there is no transcript yet;
    /// an existing transcript stays until the new one is committed.
    var isStreamingTranscript: Bool {
        isTranscribingThisSession && detail.transcript.isEmpty
    }

    /// Lines to render in the transcript tab.
    ///
    /// While WhisperKit transcribes *this* session for the first time, show
    /// the live segments. For dual-source transcription the speaker label is
    /// already known (self / other); for legacy single-file it shows "…"
    /// until the diarization pass completes.
    var transcriptLines: [TranscriptLine] {
        if isStreamingTranscript {
            let segments = (runner.transcriptionRun(for: session.path)?.liveSegments ?? [])
                .sorted { $0.start < $1.start }
            return segments.enumerated().map { idx, seg in
                TranscriptLine(
                    id: idx,
                    start: seg.start,
                    end: seg.end,
                    speaker: seg.speaker.isEmpty ? "…" : seg.speaker,
                    text: TranscriptFormatter.sanitize(seg.text),
                )
            }
        }
        return TranscriptFormatter.parse(detail.transcript)
    }

    func exportTranscript() {
        export(content: detail.namedTranscript, defaultName: "transcript", ext: "txt")
    }

    func exportSummary() {
        export(content: detail.summary, defaultName: "summary", ext: "md")
    }

    func export(content: String, defaultName: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(detail.name.isEmpty ? defaultName : detail.name).\(ext)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            statusText = "Exported to \(url.lastPathComponent)."
        } catch {
            statusText = "Export failed: \(error.localizedDescription)"
        }
    }
}

// MARK: - SessionDetailView: find (⌘F)

extension SessionDetailView {
    /// Find-bar start state for a session opened from a History search result.
    struct FindRequest: Equatable {
        let query: String
        let tab: Tab
    }
}

extension SessionDetailView {
    @ViewBuilder
    var findBar: some View {
        if findVisible {
            let count = matchCount
            FindBar(
                query: $findQuery,
                matchCount: count,
                currentIndex: clampedIndex(count),
                onNext: nextMatch,
                onPrev: prevMatch,
                onClose: closeFind,
                focused: $findFocused,
            )
            .padding(12)
        }
    }

    /// Starts the find bar from a History search result. Does not take focus
    /// away from the sidebar list.
    func applyFindRequest() {
        guard let findRequest else { return }
        activeTab = findRequest.tab
        findQuery = findRequest.query
        findVisible = true
    }

    func openFind() {
        findVisible = true
        DispatchQueue.main.async { findFocused = true }
    }

    func closeFind() {
        findVisible = false
        findQuery = ""
        findIndex = 0
    }

    func nextMatch() {
        guard matchCount > 0 else { return }
        findIndex = (findIndex + 1) % matchCount
    }

    func prevMatch() {
        guard matchCount > 0 else { return }
        findIndex = (findIndex - 1 + matchCount) % matchCount
    }

    /// Match count for the currently active tab. Drives the find bar label
    /// and navigation wrap-around.
    var matchCount: Int {
        guard findVisible, !findQuery.isEmpty else { return 0 }
        switch activeTab {
        case .transcript: return transcriptMatchLocations(in: transcriptLines).count
        case .summary:
            return TextMatcher.count(of: findQuery, in: summaryEdit.isEditing ? summaryEdit.text : summaryText)
        case .notes: return TextMatcher.count(of: findQuery, in: notes)
        }
    }

    func clampedIndex(_ count: Int) -> Int {
        count > 0 ? min(findIndex, count - 1) : 0
    }

    /// Flat list of transcript matches in reading order, each tagged with the
    /// line's array index and its occurrence within that line.
    func transcriptMatchLocations(in lines: [TranscriptLine]) -> [(lineIndex: Int, occurrence: Int)] {
        guard !findQuery.isEmpty else { return [] }
        var locations: [(Int, Int)] = []
        for (index, line) in lines.enumerated() {
            let count = TextMatcher.count(of: findQuery, in: line.text)
            for occurrence in 0..<count { locations.append((index, occurrence)) }
        }
        return locations
    }

    func activeTranscriptMatch(in lines: [TranscriptLine]) -> (lineIndex: Int, occurrence: Int)? {
        guard findVisible else { return nil }
        let locations = transcriptMatchLocations(in: lines)
        guard !locations.isEmpty else { return nil }
        return locations[clampedIndex(locations.count)]
    }
}

extension SessionDetailView {
    @ToolbarContentBuilder
    var sessionToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Export Transcript…", action: exportTranscript)
                    .disabled(detail.transcript.isEmpty)
                Button("Export Summary…", action: exportSummary)
                    .disabled(detail.summary.isEmpty)
                Button("Export Summary as PDF…", action: exportSummaryPDF)
                    .disabled(detail.summary.isEmpty)
                Button("Export Transcript as PDF…", action: exportTranscriptPDF)
                    .disabled(detail.transcript.isEmpty)
                Divider()
                Button("Delete Meeting…", role: .destructive) {
                    showDeleteConfirm = true
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(runner.isSessionInUse(session.path))
                .help(runner.isSessionInUse(session.path) ? SessionDeletionFilter.inUseHelp : "")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .help("More actions")
            .accessibilityLabel("More actions")

            Button(action: onOpenDir) {
                Image(systemName: "folder")
            }
            .help(FinderReveal.label)
            .accessibilityLabel(FinderReveal.label)
        }
    }
}
