import AppKit
import SwiftUI
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// A tall page must never make the split view of the main window taller than
/// the window. It did after a calendar event was chosen or the outline was
/// opened: the split view grew past the window and was centered in it, so the
/// sidebar and the page moved up under the toolbar and could not come back.
///
/// Each test lays out a split view like `HistoryView` in a window at the
/// smallest size the main window allows, and checks where the parts are.
@MainActor
@Suite(.serialized)
struct MainWindowHeightTests {
    /// `HistoryView` has `minWidth: 800, minHeight: 500` under a toolbar of about 52 points.
    static let windowHeight: CGFloat = 552

    @Test(
        "The session page with every header panel open stays inside the window, tab bar in sight",
        arguments: [CGSize(width: 800, height: 540), CGSize(width: 1200, height: 780)],
    )
    func sessionPageWithAllPanels(size: CGSize) async throws {
        let sample = try TallSessionSample()
        defer { sample.remove() }
        let defaults = try #require(UserDefaults(suiteName: "window-height-\(UUID().uuidString)"))
        defaults.set(true, forKey: "sessionOutlineOpen")
        defaults.set(true, forKey: "sessionMeetingContextOpen")
        let frames = try await layout(size: size) {
            SessionDetailView(
                session: sample.session,
                detail: sample.detail,
                profiles: ["default"],
                runner: PipelineRunner(),
                config: AppConfig(),
                statusText: .constant(""),
                onRename: { _ in },
                onSaveNotes: { _ in },
                onTranscribe: { _ in },
                onSummarize: { _ in },
                onOpenDir: {},
                onDelete: {},
                onSplit: { _ in },
                onRestore: { _ in },
                onDismissFailure: {},
                calendarHooks: SessionCalendarHooks(provider: FakeCalendarProvider(state: .authorized, events: [])),
                tagsRow: SessionTagsRow(tags: sample.detail.tags, allTags: [], onAdd: { _ in }, onRemove: { _ in }),
            )
            .defaultAppStorage(defaults)
        }
        try expectInside(frames)
        // The tab bar never scrolls away: it is in the window, with room for the text under it.
        let root = try #require(frames.root)
        let tabs = try #require(frames.tabs, "no tab bar found")
        #expect(tabs.minY >= root.minY, "tab bar at \(tabs.minY), window content at \(root.minY)")
        #expect(tabs.maxY <= root.maxY - 100, "tab bar ends at \(tabs.maxY), window content at \(root.maxY)")
    }

    @Test("The recording page stays inside the window")
    func recordingPage() async throws {
        let page = RecordingPage(
            startedAt: Date(),
            stoppedAt: nil,
            title: .constant("Weekly planning"),
            notes: .constant(String(repeating: "A note line.\n", count: 60)),
            mic: SourceLevel(meter: 0.5, status: .notSaved),
            system: SourceLevel(meter: 0, status: .silent),
            micDevice: "Built-in Microphone",
            appName: "Meeting app",
            plan: RecordingPageText.plan(config: AppConfig()),
            isLive: false,
            onStop: {},
            onDiscard: {},
            onCommitTitle: {},
            onOpenAudioSettings: {},
            onOpenPrivacySettings: {},
            onChangePlan: {},
        )
        try expectInside(try await layout { page })
    }

    @Test("The queue stays inside the window")
    func queue() async throws {
        let queue = QueueView(
            runner: PipelineRunner(),
            sessions: [],
            config: AppConfig(),
            onOpenSettings: {},
            onTryAgain: { _ in },
            onDismissFailure: { _ in },
        )
        try expectInside(try await layout { queue })
    }

    // MARK: - Layout

    private func expectInside(_ frames: Frames) throws {
        let root = try #require(frames.root)
        let page = try #require(frames.page)
        let firstRow = try #require(frames.firstRow)
        // Not moved up: the page and the first sidebar row start under the toolbar.
        #expect(page.minY >= root.minY - 0.5, "page starts at \(page.minY), window content at \(root.minY)")
        #expect(page.maxY <= root.maxY + 0.5, "page ends at \(page.maxY), window content at \(root.maxY)")
        #expect(page.minX >= root.minX - 0.5 && page.maxX <= root.maxX + 0.5, "page \(page), window content \(root)")
        #expect(firstRow.minX >= root.minX, "first sidebar row at \(firstRow.minX), window content at \(root.minX)")
        #expect(firstRow.minY >= root.minY, "first sidebar row at \(firstRow.minY), window content at \(root.minY)")
    }

    private func layout(
        size: CGSize = CGSize(width: 800, height: windowHeight),
        @ViewBuilder page: () -> some View,
    ) async throws -> Frames {
        _ = NSApplication.shared
        let frames = Frames()
        let view = NavigationSplitView {
            List {
                Text("Queue")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.firstRow = $0 }
                ForEach(0..<60) { Text("Meeting \($0)") }
            }
        } detail: {
            page()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.page = $0 }
        }
        .frame(minWidth: 800, minHeight: 500)
        .onPreferenceChange(SessionTabBarFrameKey.self) { frame in
            MainActor.assumeIsolated { frames.tabs = frame }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.root = $0 }
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false,
        )
        window.contentView = hosting
        defer { window.contentView = nil }
        // Let onAppear, .task and the layout run.
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
        }
        return frames
    }
}

@MainActor
private final class Frames {
    var root: CGRect?
    var page: CGRect?
    var firstRow: CGRect?
    var tabs: CGRect?
}

// MARK: - Sample

/// A session with a long header: a calendar event with a long agenda and 30
/// invited people, an outline, tags, a failure and a long summary. Invented data.
@MainActor
private struct TallSessionSample {
    let root: URL
    let session: Session
    let detail: SessionDetail

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-height-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("planning", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        SessionManager.setRecordingTimes(folder, startedAt: start, endedAt: start.addingTimeInterval(2400))
        let transcript = (0..<40).map { "[00:\(String(format: "%02d", $0)):00] Speaker 1: Line \($0)." }
            .joined(separator: "\n")
        try transcript.write(to: folder.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try String(repeating: "A line of the summary.\n\n", count: 80)
            .write(to: folder.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        let outline = SessionOutline(
            createdAt: start,
            backend: "ollama",
            model: "sample",
            transcriptSHA256: SessionOutline.sha256(transcript),
            topics: (0..<6).map { .init(title: "Topic \($0)", startSeconds: $0 * 60, summary: "What was said.") },
            decisions: (0..<4).map { .init(text: "Decision \($0)", startSeconds: $0 * 90) },
            actionItems: (0..<4).map { .init(text: "Task \($0)", owner: "Owner", startSeconds: $0 * 120) },
        )
        try outline.jsonData().write(to: folder.appendingPathComponent(SessionOutline.fileName))
        let event = CalendarEvent(
            title: "Launch planning",
            start: start,
            end: start.addingTimeInterval(2700),
            isAllDay: false,
            calendarTitle: "Work",
            externalID: "evt-launch",
            organizerEmail: "host@example.com",
            selfStatus: .accepted,
            attendees: (1...30).map { .init(name: "Guest \($0)", email: "guest\($0)@example.com", status: .accepted) },
            organizerName: "Host",
            location: "Room 3",
            agenda: (1...12).map { "Agenda item \($0): a longer line that explains the item." }
                .joined(separator: "\n"),
        )
        SessionManager.chooseCalendarEvent(folder, event)
        let failure = SessionFailure(stage: .summarization, message: "The model did not answer.")
        SessionManager.recordFailure(folder, failure)
        _ = SessionManager.updateTags(folder) { $0.add("planning") }
        session = try #require(SessionManager.listSessions(sessionsDir: root.path).first)
        detail = SessionManager.sessionDetail(folder)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
