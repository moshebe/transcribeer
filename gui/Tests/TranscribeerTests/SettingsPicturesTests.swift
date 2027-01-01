import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Draws every Settings page to PNG files for a visual check. Off unless
/// `SETTINGS_PICTURES_DIR` is set. Run it with a temporary home folder, so it
/// reads no real prompts:
///
///     CFFIXED_USER_HOME=$(mktemp -d) SETTINGS_PICTURES_DIR=/tmp/pictures \
///         swift test --filter SettingsPicturesTests
@MainActor
@Suite(.enabled(if: settingsPicturesDirectory != nil))
struct SettingsPicturesTests {
    static let hebrewProfile = "סיכום צוות"

    @Test("Draw the Settings pages")
    func drawPages() async throws {
        let output = try #require(settingsPicturesDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // Never write prompts into the real home folder.
        try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil)
        _ = NSApplication.shared
        URLProtocol.registerClass(LocalRequestsOnly.self)
        try seedPrompts()

        let full = CGSize(width: 900, height: 1700)
        let large = CGSize(width: 1200, height: 800)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for page in SettingsPage.allCases {
                let file = output.appendingPathComponent("\(page.rawValue)-\(suffix).png")
                try await draw(page: page, size: SettingsWindow.defaultSize, appearance: appearance, file: file)
            }
            // The whole page, for a check of the parts below the fold.
            for page in SettingsPage.allCases where page != .prompts && appearance == .aqua {
                let file = output.appendingPathComponent("\(page.rawValue)-full-light.png")
                try await draw(page: page, size: full, appearance: appearance, file: file)
            }
            for (sizeName, size) in [("min", SettingsWindow.minSize), ("large", large)] {
                for (profile, language) in [("standup", "english"), (Self.hebrewProfile, "hebrew")] {
                    let file = output.appendingPathComponent("prompts-\(sizeName)-\(language)-\(suffix).png")
                    try await draw(page: .prompts, size: size, appearance: appearance, profile: profile, file: file)
                }
            }
        }
    }

    private func draw(
        page: SettingsPage,
        size: CGSize,
        appearance: NSAppearance.Name,
        profile: String? = nil,
        file: URL,
    ) async throws {
        SettingsRouter.shared.page = page
        SettingsRouter.shared.requestedProfile = profile
        var config = AppConfig()
        config.meetingAutoRecord = true
        let root = SettingsView(config: .constant(config), onboardingState: OnboardingState())
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false,
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: root)
        window.setContentSize(size)
        window.orderFrontRegardless()
        // Let `.task` and `onAppear` work finish before drawing.
        try await Task.sleep(for: .milliseconds(1500))

        let frameView = try #require(window.contentView?.superview)
        frameView.layoutSubtreeIfNeeded()
        let bitmap = try #require(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: file)
        window.orderOut(nil)
        // Remove the views, so this page's Prompts view does not take the
        // profile meant for the next picture.
        window.contentView = nil
        window.close()
    }

    private func seedPrompts() throws {
        let standup = PromptProfileManager.presets.first { $0.id == "standup" }?.content ?? "Standup"
        try PromptProfileManager.save(name: "standup", content: standup)
        try PromptProfileManager.save(name: "weekly review", content: "Summarize the weekly review.")
        try PromptProfileManager.save(name: Self.hebrewProfile, content: """
            סכם את הפגישה בעברית, בפסקאות קצרות.

            התחל בסקירה של שלוש עד חמש שורות: מה הייתה מטרת הפגישה ומה הוחלט.

            אחר כך כתוב את הנקודות החשובות, כל אחת עם ההקשר שלה: מי אמר, למה זה חשוב, ואילו מספרים ותאריכים נאמרו.

            Keep product names in English, for example Release 2.4 or the API gateway.

            בסוף, כתוב רשימה של משימות: מי, מה, ועד מתי.
            """)
    }
}

private let settingsPicturesDirectory = ProcessInfo.processInfo.environment["SETTINGS_PICTURES_DIR"]
    .map { URL(fileURLWithPath: $0) }

/// Fails every request that leaves this Mac, so drawing the pages makes no
/// remote calls.
private final class LocalRequestsOnly: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool {
        let host = request.url?.host ?? ""
        return !["localhost", "127.0.0.1", "::1"].contains(host)
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
