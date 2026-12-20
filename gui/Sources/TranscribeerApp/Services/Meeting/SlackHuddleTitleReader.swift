import AppKit
import ApplicationServices
import os

/// Names a Slack huddle session.
///
/// Slack has no API we can read without a token, so the name comes from two places:
/// 1. Slack's window titles through Accessibility, but only when the user has
///    already granted it (for the Zoom enricher or the hotkey). This reader never
///    asks for the permission.
/// 2. Otherwise the fixed `fallbackTitle`. A calendar match still replaces it later.
enum SlackHuddleTitleReader {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "slack-title")

    /// Session name when no window title names the huddle.
    static let fallbackTitle = "Slack huddle"

    /// The huddle title, or `fallbackTitle`. Never `nil` and never prompts.
    static func meetingTitle() async -> String {
        await Task.detached(priority: .utility) { readWindowTitle() }.value ?? fallbackTitle
    }

    // MARK: - Parsing

    /// Pick the huddle name from Slack's window titles.
    ///
    /// Slack titles a window `<view> - <workspace> - Slack`. Only a `<view>`
    /// segment that mentions a huddle and names something more than "Huddle"
    /// counts: the sidebar page is titled "Huddles", and a bare "Huddle" says
    /// nothing the fallback does not. A plain channel title is not used, because
    /// it shows the conversation the user reads, which may not be the huddle.
    static func huddleTitle(fromWindowTitles titles: [String]) -> String? {
        for title in titles {
            let view = title.components(separatedBy: " - ")[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = view.lowercased()
            guard lowered.contains("huddle"),
                  !["huddle", "huddles"].contains(lowered)
            else { continue }
            return view
        }
        return nil
    }

    // MARK: - Accessibility

    private static func readWindowTitle() -> String? {
        assert(!Thread.isMainThread)
        guard AXIsProcessTrusted() else {
            logger.info("AX not trusted — using the fallback Slack title")
            return nil
        }
        let titles = NSWorkspace.shared.runningApplications
            .filter { $0.bundleIdentifier == MeetingDetector.slackBundleID }
            .flatMap { windowTitles(pid: $0.processIdentifier) }
        let title = huddleTitle(fromWindowTitles: titles)
        // Window titles name channels and people, so log only the outcome.
        logger.info("slack windows=\(titles.count, privacy: .public) huddleTitle=\(title != nil, privacy: .public)")
        return title
    }

    private static func windowTitles(pid: pid_t) -> [String] {
        let axApp = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return [] }
        return windows.compactMap { window in
            var title: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success
            else { return nil }
            return title as? String
        }
    }
}
