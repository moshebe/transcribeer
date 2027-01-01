import AppKit
import Foundation
import SwiftUI
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Renders the speaker screens to PNG files for review, with invented data.
/// Runs only when `TRANSCRIBEER_SPEAKER_PICTURES` names an output folder:
///
///     TRANSCRIBEER_SPEAKER_PICTURES=/tmp/pictures swift test --filter SpeakerPicturesTests
@MainActor
@Suite(.enabled(if: SpeakerPicturesFolder.url != nil))
struct SpeakerPicturesTests {
    static var folder: URL? { SpeakerPicturesFolder.url }

    private static let english = """
    [00:00 -> 00:06] Speaker 0: Let's look at the plan for the new office.
    [00:06 -> 00:14] Speaker 1: I have the floor plans here. The second floor has room for twelve desks.
    [00:14 -> 00:19] Speaker 0: Great. Can we keep one room for calls?
    [00:19 -> 00:25] Them: From the remote side: please add a screen in that room.
    [00:25 -> 00:31] Speaker 2: I can order one this week.
    """

    private static let hebrew = """
    [00:00 -> 00:06] Speaker 0: בואו נעבור על התוכנית למשרד החדש.
    [00:06 -> 00:14] Speaker 1: יש לי כאן את תוכניות הקומה. בקומה השנייה יש מקום לשנים עשר שולחנות.
    [00:14 -> 00:19] Speaker 0: מצוין. אפשר לשמור חדר אחד לשיחות?
    [00:19 -> 00:25] Them: מהצד המרוחק: בבקשה להוסיף מסך בחדר הזה.
    [00:25 -> 00:31] Speaker 2: אני יכול להזמין אחד השבוע.
    """

    @Test("Render the speaker screens in light and dark, English and Hebrew")
    func renderAll() async throws {
        let folder = try #require(Self.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for isHebrew in [false, true] {
            let names = isHebrew
                ? SpeakerNames(["Speaker 0": "נועה", "Speaker 1": "אלי", "Them": "דנה"])
                : SpeakerNames(["Speaker 0": "Noa", "Speaker 1": "Eli", "Them": "Dana"])
            let people = isHebrew ? ["נועה", "אלי", "דנה", "שי"] : ["Noa Bar", "Eli Tal", "Dana Ron", "Sam Lev"]
            let lines = TranscriptParser.parse(isHebrew ? Self.hebrew : Self.english)
            for dark in [false, true] {
                let suffix = "\(dark ? "dark" : "light")-\(isHebrew ? "he" : "en")"
                try await render(transcript(lines, names: names), dark, folder, "transcript-named-\(suffix)")
                let popover = SpeakerRenamePopover(
                    label: "Speaker 2",
                    currentName: nil,
                    people: people,
                    onSave: { _ in },
                    onCancel: {},
                )
                try await render(AnyView(popover), dark, folder, "rename-popover-\(suffix)")
                let named = SpeakerRenamePopover(
                    label: "Speaker 0",
                    currentName: names.byLabel["Speaker 0"],
                    people: people,
                    onSave: { _ in },
                    onCancel: {},
                )
                try await render(AnyView(named), dark, folder, "rename-popover-named-\(suffix)")
                try await render(banner(), dark, folder, "summary-offer-\(suffix)")
                try await render(question(isHebrew: isHebrew), dark, folder, "fix-question-\(suffix)")
            }
        }
    }

    @Test("Render the separation after a saved transcript: the status line and the summary tab")
    func renderSeparation() async throws {
        let folder = try #require(Self.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let english = """
        [00:00 -> 00:06] You: Let's look at the plan for the new office.
        [00:06 -> 00:14] You: I have the floor plans here. The second floor has room for twelve desks.
        [00:19 -> 00:25] Them: From the remote side: please add a screen in that room.
        """
        let hebrew = """
        [00:00 -> 00:06] You: בואו נעבור על התוכנית למשרד החדש.
        [00:06 -> 00:14] You: יש לי כאן את תוכניות הקומה. בקומה השנייה יש מקום לשנים עשר שולחנות.
        [00:19 -> 00:25] Them: מהצד המרוחק: בבקשה להוסיף מסך בחדר הזה.
        """
        for isHebrew in [false, true] {
            let lines = TranscriptParser.parse(isHebrew ? hebrew : english)
            for dark in [false, true] {
                let suffix = "\(dark ? "dark" : "light")-\(isHebrew ? "he" : "en")"
                for running in [false, true] {
                    let name = running ? "separating" : "separation-waits"
                    try await render(separationPage(lines, running: running), dark, folder, "\(name)-\(suffix)")
                }
            }
        }
        for dark in [false, true] {
            try await render(summaryWaits(), dark, folder, "summary-after-speakers-\(dark ? "dark" : "light")")
        }
    }

    /// The transcript tab status over the saved transcript, while the
    /// separation of a recording job waits for the recording or runs.
    private func separationPage(_ lines: [TranscriptLine], running: Bool) -> AnyView {
        let runner = PipelineRunner()
        let session = URL(fileURLWithPath: "/tmp/picture-session")
        let item = QueuedSession(session: session, config: AppConfig(), job: .recording(summarize: true))
        let job = ProcessingJob(item: item, order: 1)
        job.stage = .separation
        job.phase = running ? .running : .betweenStages
        job.transcription.speakerStage = running ? .running : .waitingForRecording
        runner.jobs = [job]
        return AnyView(
            VStack(alignment: .trailing, spacing: 8) {
                FixSpeakersStatus(runner: runner, session: session)
                    .padding(.horizontal, 20)
                transcript(lines, names: SpeakerNames())
            }
            .padding(.top, 10)
            .frame(width: 760),
        )
    }

    /// The summary tab while the summary waits for the speakers.
    private func summaryWaits() -> AnyView {
        let message = SessionDetailLogic.message(.init(stage: .summarization, work: .speakersFirst, canRun: false))
        return AnyView(
            PanelMessage(title: message.title, detail: message.detail) {
                ProgressView().controlSize(.small)
            }
            .frame(width: 760, height: 260),
        )
    }

    private func transcript(_ lines: [TranscriptLine], names: SpeakerNames) -> AnyView {
        AnyView(
            TranscriptView(
                lines: lines,
                onSeek: { _ in },
                playheadTime: nil,
                isStreaming: false,
                otherLabel: "Them",
                speakerNames: names,
                people: [],
                onRenameSpeaker: { _, _ in },
            )
            .frame(width: 760, height: 300),
        )
    }

    /// The banner after "Fix Speakers", drawn with the runner's offer set.
    private func banner() -> AnyView {
        let runner = PipelineRunner()
        let session = URL(fileURLWithPath: "/tmp/picture-session")
        runner.summaryOutdatedSessions[PipelineRunner.pathKey(session)] = .speakersFixed
        return AnyView(
            SummaryOutdatedBanner(runner: runner, session: session, hasSummary: true) {}
                .frame(width: 760),
        )
    }

    /// The text of the question before it runs, in an alert-like box (the
    /// system alert itself can't be drawn here).
    private func question(isHebrew: Bool) -> AnyView {
        let name = isHebrew ? "תכנון המשרד" : "Office planning"
        return AnyView(
            VStack(alignment: .leading, spacing: 10) {
                Text(SpeakerFixText.title(name: name)).font(.headline)
                Text(SpeakerFixText.message(plan: .lines([]), audioSeconds: 58 * 60))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") {}
                    Button("Fix Speakers") {}.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 380),
        )
    }

    private func render(_ view: AnyView, _ dark: Bool, _ folder: URL, _ name: String) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .textBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = hosting.appearance
        window.contentView = hosting
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        let size = hosting.fittingSize
        window.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }
}

enum SpeakerPicturesFolder {
    static let url = ProcessInfo.processInfo.environment["TRANSCRIBEER_SPEAKER_PICTURES"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
}
