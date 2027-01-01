import AppKit
import Foundation
import SwiftUI
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Draws the outline on the session page and the outline settings to PNG
/// files, with invented data. Off unless `TRANSCRIBEER_OUTLINE_PICTURES`
/// names a folder. Run it with a temporary home folder:
///
///     CFFIXED_USER_HOME=$(mktemp -d) TRANSCRIBEER_OUTLINE_PICTURES=/tmp/pictures \
///         swift test --filter OutlinePicturesTests
@MainActor
@Suite(.enabled(if: OutlinePicturesFolder.url != nil))
struct OutlinePicturesTests {
    @Test("Draw the outline panel and the outline settings")
    func drawAll() async throws {
        let folder = try #require(OutlinePicturesFolder.url)
        try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: "sessionOutlineOpen") }

        for (appearance, scheme) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for (language, sample) in [("en", Sample.english), ("he", Sample.hebrew)] {
                defaults.set(true, forKey: "sessionOutlineOpen")
                try await draw(page(sample), appearance, folder, "outline-open-\(language)-\(scheme)")
                defaults.set(false, forKey: "sessionOutlineOpen")
                try await draw(page(sample), appearance, folder, "outline-closed-\(language)-\(scheme)")
            }
            defaults.set(false, forKey: "sessionOutlineOpen")
            try await draw(page(Sample.english, stale: true), appearance, folder, "outline-stale-en-\(scheme)")
            try await draw(page(Sample.english, making: true), appearance, folder, "outline-making-en-\(scheme)")
            try await draw(usage(), appearance, folder, "usage-details-\(scheme)")
        }

        let sessions = try Sample.sessionsFolder()
        defer { try? FileManager.default.removeItem(at: sessions) }
        for (appearance, scheme) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for backend in [LLMBackend.openai, .claudeSubscription] {
                let view = settings(sessions: sessions, backend: backend)
                try await draw(view, appearance, folder, "settings-\(backend.rawValue)-\(scheme)", wait: 12)
            }
        }
    }

    // MARK: - Views

    /// The usage details of the session header, with the outline row.
    private func usage() throws -> AnyView {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("outline-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func record(_ model: String, _ input: Int, _ output: Int, _ cost: Double) -> [String: Any] {
            PipelineUsage(
                backend: "openai",
                model: model,
                inputTokens: input,
                outputTokens: output,
                audioSeconds: nil,
                costUSD: cost,
                durationSeconds: 14,
                completedAt: Date(timeIntervalSince1970: 1_800_000_000),
            ).dict()
        }
        let meta: [String: Any] = [
            "summarization_meta": record("gpt-4o-mini", 9_400, 820, 0.0019),
            SessionManager.outlineUsageKey: record("gpt-4o-mini", 10_100, 760, 0.0020),
        ]
        try JSONSerialization.data(withJSONObject: meta).write(to: folder.appendingPathComponent("meta.json"))
        let detail = SessionManager.sessionDetail(folder)
        return AnyView(SessionUsageGrid(detail: detail).background(Color(nsColor: .windowBackgroundColor)))
    }

    private func page(_ sample: Sample, stale: Bool = false, making: Bool = false) -> AnyView {
        var tags = SessionTags()
        tags.add(sample.tag)
        let loaded = SessionOutline.Loaded(outline: sample.outline, status: stale ? .stale : .fresh)
        return AnyView(
            VStack(alignment: .leading, spacing: 14) {
                let isRTL = TextDirection.paragraphDirection(sample.title) == .rightToLeft
                DirectionalText(sample.title)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
                SessionTagsRow(tags: tags, allTags: SessionTags.builtIn, onAdd: { _ in }, onRemove: { _ in })
                if making { OutlineProgressRow() }
                SessionOutlinePanel(
                    loaded: loaded,
                    suggestedTags: SessionOutlinePanel.openSuggestions(sample.outline, tags: tags),
                    onSeek: { _ in },
                    onAcceptTag: { _ in },
                )
                Picker("", selection: .constant(0)) {
                    Text("Summary").tag(0)
                    Text("Transcript").tag(1)
                    Text("Notes").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.vertical, 20)
            .pageColumn()
            .frame(width: 780)
            .background(Color(nsColor: .textBackgroundColor)),
        )
    }

    private func settings(sessions: URL, backend: LLMBackend) -> AnyView {
        var config = AppConfig()
        config.sessionsDir = sessions.path
        config.llmBackend = backend.rawValue
        config.llmModel = backend == .openai ? "gpt-4o-mini" : "sonnet"
        return AnyView(
            Form {
                OutlineSettingsSection(config: .constant(config), save: {}, runner: PipelineRunner())
            }
            .formStyle(.grouped)
            .frame(width: 640, height: 230),
        )
    }

    private func draw(
        _ view: AnyView,
        _ appearance: NSAppearance.Name,
        _ folder: URL,
        _ name: String,
        wait: Int = 6,
    ) async throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: appearance)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.appearance = hosting.appearance
        window.contentView = hosting
        for _ in 0..<wait {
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

enum OutlinePicturesFolder {
    static let url = ProcessInfo.processInfo.environment["TRANSCRIBEER_OUTLINE_PICTURES"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
}

// MARK: - Sample data

/// Invented meetings for the pictures.
private struct Sample {
    let title: String
    let tag: String
    let outline: SessionOutline

    static let english = Self(
        title: "Go-live check-in",
        tag: "Team sync",
        outline: SessionOutline(
            createdAt: Date(),
            backend: "openai",
            model: "gpt-4o-mini",
            transcriptSHA256: "",
            topics: [
                .init(title: "Go-live date", startSeconds: 0, endSeconds: 250, summary: "The go-live moves to March."),
                .init(title: "Audit findings", startSeconds: 250, endSeconds: 820),
                .init(title: "Weekend support rota", startSeconds: 820, endSeconds: 1_400),
                .init(title: "Hiring for the support team", startSeconds: 1_400, endSeconds: 2_100),
                .init(title: "Budget for tooling", startSeconds: 2_100, endSeconds: 6_000),
                .init(title: "Next steps", startSeconds: 6_005, endSeconds: 6_200),
            ],
            decisions: [.init(text: "The go-live moves to March the tenth", startSeconds: 14)],
            actionItems: [
                .init(
                    text: "Ask the team for a weekend volunteer",
                    owner: "Maya Stone",
                    due: "by Thursday",
                    startSeconds: 101,
                ),
                .init(text: "Send the audit notes to Maya", owner: "Alex Kim", due: "tomorrow", startSeconds: 6_005),
                .init(text: "Check the tooling quote", startSeconds: 2_410),
            ],
            keywords: ["go-live", "audit", "support rota"],
            suggestedTags: ["Customer", "Directors"],
        ),
    )

    static let hebrew = Self(
        title: "סנכרון צוות שבועי",
        tag: "Team sync",
        outline: SessionOutline(
            createdAt: Date(),
            backend: "claude_subscription",
            model: "sonnet",
            transcriptSHA256: "",
            topics: [
                .init(title: "מועד העלייה לאוויר", startSeconds: 0, endSeconds: 300),
                .init(title: "ממצאי הביקורת", startSeconds: 300, endSeconds: 900),
                .init(title: "תורנות סוף שבוע", startSeconds: 900, endSeconds: 1_500),
                .init(title: "גיוס לצוות התמיכה", startSeconds: 1_500, endSeconds: 2_000),
            ],
            decisions: [.init(text: "העלייה לאוויר נדחית לעשרה במרץ", startSeconds: 40)],
            actionItems: [
                .init(text: "לבקש מתנדב לסוף השבוע", owner: "מאיה", due: "עד יום חמישי", startSeconds: 930),
                .init(text: "לשלוח את סיכום הביקורת", owner: "אלכס", due: "מחר", startSeconds: 610),
            ],
            keywords: ["ביקורת", "תורנות"],
            suggestedTags: ["Customer"],
        ),
    )

    /// Three older sessions with transcripts and no outline.
    static func sessionsFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-outline-pictures-\(UUID().uuidString)", isDirectory: true)
        let line = "[00:00 -> 00:05] Maya Stone: We talked about the go-live and the support rota for a while.\n"
        for index in 1...3 {
            let folder = root.appendingPathComponent("2026-11-0\(index)-1000", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try String(repeating: line, count: 400 * index)
                .write(to: folder.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        }
        return root
    }
}
