import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Draws the New Profile sheet's "Create with AI" states with sample data
/// to PNG files for a visual check. Off unless `AI_PROFILE_PICTURES_DIR` is set:
///
///     AI_PROFILE_PICTURES_DIR=/tmp/pictures swift test --filter AIProfilePicturesTests
@MainActor
@Suite(.enabled(if: aiProfilePicturesDirectory != nil))
struct AIProfilePicturesTests {
    enum Shot: String, CaseIterable {
        case describe, writing, done, change, error, notready
    }

    struct Sample {
        let description: String
        let reply: String
        let change: String
        let changeReply: String

        static let english = Self(
            description: "Weekly sync with a customer team. Show risks, what we promised, and next steps "
                + "with owners. Short.",
            reply: """
                Name: customer-weekly

                You summarize a weekly call between our team and a customer, for a reader \
                who was not in the call. Write in the language of the transcript.

                - **Overview** — two sentences on the state of the account.
                - **Risks** — anything that can delay or stop the project, with who raised it.
                - **Promises we made** — each commitment, who owns it, and the date if said.
                - **Promises they made** — what the customer agreed to do.
                - **Next steps** — owner, action and date.
                - **Open questions** — what is still not clear.

                Keep it short: at most 250 words. Use only what the transcript says, and leave \
                out a section with no content. Quote numbers and dates exactly.
                """,
            change: "Add a section for budget",
            changeReply: "Name: x\n\nYou summarize a weekly call between our team and a customer.\n\n- **Budget** —",
        )

        static let hebrew = Self(
            description: "שיחה שבועית עם לקוח. חשוב לי לראות סיכונים, הבטחות שנתנו והצעדים הבאים. קצר.",
            reply: """
                Name: לקוח-שבועי

                אתה מסכם שיחה שבועית בין הצוות שלנו ללקוח, עבור מי שלא היה בשיחה. \
                כתוב בשפת התמליל.

                - **סקירה** — שני משפטים על מצב הלקוח.
                - **סיכונים** — כל מה שיכול לעכב את הפרויקט, ומי העלה אותו.
                - **הבטחות שנתנו** — כל התחייבות, מי אחראי, ותאריך אם נאמר.
                - **הבטחות של הלקוח** — מה הלקוח הסכים לעשות.
                - **צעדים הבאים** — מי, מה ומתי.

                קצר: עד 250 מילים. השתמש רק במה שנאמר בתמליל, ודלג על חלק בלי תוכן.
                """,
            change: "הוסף חלק על תקציב",
            changeReply: "Name: x\n\nאתה מסכם שיחה שבועית בין הצוות שלנו ללקוח.\n\n- **תקציב** —",
        )
    }

    @Test("Draw the Create with AI states")
    func drawStates() async throws {
        let output = try #require(aiProfilePicturesDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (language, sample) in [("en", Sample.english), ("he", Sample.hebrew)] {
            for shot in Shot.allCases {
                for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                    let draft = try await makeDraft(shot, sample: sample)
                    let file = output.appendingPathComponent("ai-profile-\(shot.rawValue)-\(language)-\(suffix).png")
                    try await draw(draft, shot: shot, hebrew: language == "he", appearance: appearance, file: file)
                    draft.cancel()
                }
            }
        }
        try await drawTemplate(output.appendingPathComponent("ai-profile-template-en-light.png"))
    }

    // MARK: - States

    private func makeDraft(_ shot: Shot, sample: Sample) async throws -> PromptProfileDraft {
        var config = AppConfig()
        config.llmBackend = shot == .notready || shot == .error ? "openai" : "ollama"
        config.llmModel = shot == .notready || shot == .error ? "gpt-4.1-mini" : "llama3.1"
        config.ollamaHost = "http://localhost:11434"
        let hangs = HangFlag()
        let draft = PromptProfileDraft(
            config: config,
            existing: ["default", "standup"],
            call: { _, message, onText in
                if shot == .error { throw PictureError() }
                let isChange = message.contains("<change>")
                if hangs.value {
                    let partial = isChange ? sample.changeReply : String(sample.reply.prefix(260))
                    onText(partial)
                    try await Task.sleep(for: .seconds(600))
                }
                onText(isChange ? sample.changeReply : sample.reply)
                return nil
            },
            checkLimit: { _ in },
            recordUsage: { _, _ in },
        )
        let probe = PromptProfileWriter.ServiceProbe(
            hasAPIKey: { _ in shot != .notready },
            gcloudReady: { true },
            tool: { _ in .init(executable: nil, signedIn: false, detail: nil, usesAPIKey: false) },
        )
        await draft.checkService(probe: probe)
        draft.description = sample.description
        switch shot {
        case .describe, .notready:
            break
        case .writing:
            hangs.value = true
            draft.write()
        case .done, .change:
            draft.write()
            try await Task.sleep(for: .milliseconds(50))
            if shot == .change {
                hangs.value = true
                draft.changeRequest = sample.change
                draft.requestChange()
            }
        case .error:
            draft.write()
        }
        try await Task.sleep(for: .milliseconds(50))
        return draft
    }

    final class HangFlag: @unchecked Sendable {
        var value = false
    }

    struct PictureError: LocalizedError {
        var errorDescription: String? {
            "The summary service is busy or unreachable (HTTP 503). Tried 3 times. Try again later."
        }
    }

    private static let probe = PromptProfileWriter.ServiceProbe(
        hasAPIKey: { _ in true },
        gcloudReady: { true },
        tool: { _ in .init(executable: nil, signedIn: false, detail: nil, usesAPIKey: false) },
    )

    // MARK: - Drawing

    private func draw(
        _ draft: PromptProfileDraft,
        shot: Shot,
        hebrew: Bool,
        appearance: NSAppearance.Name,
        file: URL,
    ) async throws {
        let probe = PromptProfileWriter.ServiceProbe(
            hasAPIKey: { _ in shot != .notready },
            gcloudReady: { true },
            tool: { _ in .init(executable: nil, signedIn: false, detail: nil, usesAPIKey: false) },
        )
        let sheet = NewProfileSheet(existing: draft.existing, draft: draft, probe: probe) { _, _ in }
            .environment(SettingsRouter.shared)
            .environment(\.locale, Locale(identifier: hebrew ? "he_IL" : "en_US"))
            .environment(\.layoutDirection, hebrew ? .rightToLeft : .leftToRight)
        try await render(AnyView(sheet), appearance: appearance, file: file)
    }

    private func drawTemplate(_ file: URL) async throws {
        let sheet = NewProfileSheet(existing: ["default"], mode: .template, probe: Self.probe) { _, _ in }
            .environment(SettingsRouter.shared)
        try await render(AnyView(sheet), appearance: .aqua, file: file)
    }

    private func render(_ view: AnyView, appearance: NSAppearance.Name, file: URL) async throws {
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: CGSize(width: 560, height: 540)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(600))
        window.setContentSize(hosting.fittingSize)
        try await Task.sleep(for: .milliseconds(600))
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}

private let aiProfilePicturesDirectory = ProcessInfo.processInfo.environment["AI_PROFILE_PICTURES_DIR"]
    .map { URL(fileURLWithPath: $0) }
