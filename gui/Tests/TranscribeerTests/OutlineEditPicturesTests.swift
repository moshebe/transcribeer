import AppKit
import Foundation
import SwiftUI
import Testing
import TranscribeerSessions
@testable import TranscribeerApp

/// Draws the editable outline to PNG files, with invented data. Off unless
/// `TRANSCRIBEER_OUTLINE_EDIT_PICTURES` names a folder. Run it with a
/// temporary home folder:
///
///     CFFIXED_USER_HOME=$(mktemp -d) TRANSCRIBEER_OUTLINE_EDIT_PICTURES=/tmp/pictures \
///         swift test --filter OutlineEditPicturesTests
@MainActor
@Suite(.enabled(if: OutlineEditPicturesFolder.url != nil))
struct OutlineEditPicturesTests {
    @Test("Draw the editable outline")
    func drawAll() async throws {
        let folder = try #require(OutlineEditPicturesFolder.url)
        try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "sessionOutlineOpen")
        defer { defaults.removeObject(forKey: "sessionOutlineOpen") }
        let session = FileManager.default.temporaryDirectory.appendingPathComponent("outline-edit-\(UUID().uuidString)")

        for (appearance, scheme) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            try await draw(page(Sample.english, session: session), appearance, folder, "done-en-\(scheme)")
            try await draw(page(Sample.hebrew, session: session), appearance, folder, "done-he-\(scheme)")
            let editEnglish = OutlineEditState(center: NotificationCenter())
            editEnglish.begin(
                .item(.init(.actionItem, 1)),
                current: Sample.english.outline.text(of: .init(.actionItem, 1)),
                session: session,
                base: Sample.english.outline.createdAt,
                apply: { _, _, _ in },
            )
            let editPage = page(Sample.english, session: session, state: editEnglish)
            try await draw(editPage, appearance, folder, "edit-en-\(scheme)")
            let editHebrew = OutlineEditState(center: NotificationCenter())
            editHebrew.begin(.new(.actionItem), current: nil, session: session, base: .distantPast) { _, _, _ in }
            editHebrew.text = "לתאם פגישה עם הספק"
            editHebrew.owner = "נועה"
            try await draw(page(Sample.hebrew, session: session, state: editHebrew), appearance, folder, "add-he-\(scheme)")
            try await draw(page(Sample.long, session: session), appearance, folder, "long-en-\(scheme)")
            try await draw(
                page(Sample.english, session: session, stale: true),
                appearance,
                folder,
                "stale-edited-en-\(scheme)",
            )
            try await draw(page(Sample.empty, session: session), appearance, folder, "empty-edited-en-\(scheme)")
        }
    }

    // MARK: - Views

    private func page(
        _ sample: Sample,
        session: URL,
        state: OutlineEditState? = nil,
        stale: Bool = false,
    ) -> AnyView {
        let state = state ?? OutlineEditState(center: NotificationCenter())
        let loaded = SessionOutline.Loaded(outline: sample.outline, status: stale ? .stale : .fresh)
        let editing = OutlinePanelEditing(
            state: state,
            session: session,
            apply: { _, _, _ in },
            makeNewOutline: {},
            restorePrevious: nil,
        )
        return AnyView(
            VStack(alignment: .leading, spacing: 14) {
                let isRTL = TextDirection.paragraphDirection(sample.title) == .rightToLeft
                DirectionalText(sample.title)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
                SessionOutlinePanel(
                    loaded: loaded,
                    suggestedTags: [],
                    onSeek: { _ in },
                    onAcceptTag: { _ in },
                    editing: editing,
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

    private func draw(_ view: AnyView, _ appearance: NSAppearance.Name, _ folder: URL, _ name: String) async throws {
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

enum OutlineEditPicturesFolder {
    static let url = ProcessInfo.processInfo.environment["TRANSCRIBEER_OUTLINE_EDIT_PICTURES"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
}

// MARK: - Sample data

/// Invented meetings for the pictures.
private struct Sample {
    let title: String
    let outline: SessionOutline

    static let english = Self(
        title: "Go-live check-in",
        outline: SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "openai",
            model: "gpt-4o-mini",
            transcriptSHA256: "",
            topics: [
                .init(title: "Go-live date", startSeconds: 0, summary: "The go-live moves to March."),
                .init(title: "Audit findings", startSeconds: 250),
                .init(title: "Weekend support rota", startSeconds: 820),
                .init(title: "Open questions", startSeconds: nil),
            ],
            decisions: [
                .init(text: "The go-live moves to March the tenth", startSeconds: 14),
                .init(text: "Keep the weekend rota for one more month", startSeconds: nil),
            ],
            actionItems: [
                .init(
                    text: "Ask the team for a weekend volunteer",
                    owner: "Maya Stone",
                    due: "by Thursday",
                    startSeconds: 101,
                    done: true,
                ),
                .init(text: "Send the audit notes to Maya", owner: "Alex Kim", due: "tomorrow", startSeconds: 6_005),
                .init(text: "Book the support rota meeting", owner: "Maya Stone", startSeconds: nil),
            ],
            editedAt: Date(timeIntervalSince1970: 1_800_000_500),
        ),
    )

    static let hebrew = Self(
        title: "סנכרון צוות שבועי",
        outline: SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "claude_subscription",
            model: "sonnet",
            transcriptSHA256: "",
            topics: [
                .init(title: "מועד העלייה לאוויר", startSeconds: 0),
                .init(title: "ממצאי הביקורת", startSeconds: 300),
                .init(title: "תורנות סוף שבוע", startSeconds: 900),
            ],
            decisions: [.init(text: "העלייה לאוויר נדחית לעשרה במרץ", startSeconds: 40)],
            actionItems: [
                .init(text: "לבקש מתנדב לסוף השבוע", owner: "מאיה", due: "עד יום חמישי", startSeconds: 930, done: true),
                .init(text: "לשלוח את סיכום הביקורת ל-Alex", owner: "אלכס", due: "מחר", startSeconds: 610),
            ],
            editedAt: Date(timeIntervalSince1970: 1_800_000_500),
        ),
    )

    static let long = Self(
        title: "Quarterly planning",
        outline: SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "openai",
            model: "gpt-4o-mini",
            transcriptSHA256: "",
            topics: (0..<8).map { .init(title: "Planning topic \($0 + 1)", startSeconds: $0 * 300) },
            decisions: (0..<4).map { .init(text: "Decision number \($0 + 1) for the quarter", startSeconds: $0 * 400) },
            actionItems: (0..<14).map { index in
                .init(
                    text: "Follow-up task \(index + 1) from the planning meeting",
                    owner: index.isMultiple(of: 3) ? "Dana Levi" : nil,
                    startSeconds: index * 200,
                    done: index.isMultiple(of: 4),
                )
            },
            editedAt: Date(timeIntervalSince1970: 1_800_000_500),
        ),
    )

    static let empty = Self(
        title: "Short call",
        outline: SessionOutline(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            backend: "openai",
            model: "gpt-4o-mini",
            transcriptSHA256: "",
            editedAt: Date(timeIntervalSince1970: 1_800_000_500),
        ),
    )
}
