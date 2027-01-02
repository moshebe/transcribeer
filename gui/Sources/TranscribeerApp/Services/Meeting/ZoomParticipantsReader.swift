import AppKit
import ApplicationServices
import Foundation
import os
import TranscribeerSessions

/// Reads the current Zoom meeting participants via the Accessibility API.
///
/// Passive / read-only: never opens, closes, or otherwise manipulates Zoom's UI.
/// When the participants side panel is closed, `lookup()` returns `.panelClosed`
/// and callers should keep using their last-known snapshot (or nothing).
///
/// Tree shape (confirmed via Accessibility Inspector, Zoom Workplace 2026.x):
/// ```
/// zoom.us (application)              [NSApplication]
/// └── Zoom Meeting (window)          [ZPConfMainWindow]
///     └── scroll area                [NSScrollView]
///         └── Participants list (outline) [ZMPlistOutlineView]
///             └── cell               [ZMPlistTableCellView]       ← one per participant
///                 ├── "Name Profile button"      (bubble)
///                 ├── "Name (Host, me)"          (static text)    ← primary label
///                 ├── "Unmute" / "Mute"          (button)         ← host-only
///                 ├── "More options for Name, collapsed" (button)
///                 ├── "Computer audio muted"     (image)
///                 └── "Video on" / "Video off"   (image)
/// ```
enum ZoomParticipantsReader {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "zoom-participants")

    private static let zoomBundles: Set<String> = ["us.zoom.xos", "us.zoom.caphost"]

    /// Depth cap for descendant traversal — each Zoom meeting window is ~5 levels
    /// deep to the outline. 8 gives margin without runaway work.
    private static let maxTraversalDepth = 8

    // MARK: - Public API

    struct Participant: Equatable, Identifiable, Sendable {
        /// Position in the participants outline (0-based). Not stable across joins/leaves.
        let id: Int
        let displayName: String
        /// Raw AX label, preserved for debugging (`"Alice (Host, me)"`).
        let rawLabel: String
        let isMe: Bool
        let isHost: Bool
        let isCoHost: Bool
        let isGuest: Bool
        let isSpeaking: Bool
        let micState: MicState
        let videoState: VideoState
    }

    enum MicState: String, Equatable, Sendable {
        case unknown, muted, unmuted, phone, noAudio
    }

    enum VideoState: String, Equatable, Sendable {
        case unknown, on, off
    }

    struct Snapshot: Equatable, Sendable {
        let participants: [Participant]
        let readAt: Date
        var count: Int { participants.count }
    }

    /// Outcome of a single lookup attempt. Distinct cases let the watcher log
    /// transitions (`panelClosed → found(3) → panelClosed`) without noise.
    enum LookupState: Equatable, Sendable {
        case zoomNotRunning
        case noMeetingWindow
        case panelClosed
        case found(count: Int)
        case axError(String)

        var shortDescription: String {
            switch self {
            case .zoomNotRunning: "zoom-not-running"
            case .noMeetingWindow: "no-meeting-window"
            case .panelClosed: "panel-closed"
            case .found(let n): "found(\(n))"
            case .axError(let msg): "ax-error(\(msg))"
            }
        }
    }

    struct LookupResult: Sendable {
        let state: LookupState
        let snapshot: Snapshot?
    }

    /// Blocking AX lookup; callers must run this off the main thread.
    static func lookup(now: () -> Date = Date.init) -> LookupResult {
        assert(!Thread.isMainThread)
        if !AXIsProcessTrusted() {
            logger.info("AX not trusted — cannot read zoom participants")
            return LookupResult(state: .axError("not-trusted"), snapshot: nil)
        }
        guard let zoomApp = runningZoom() else {
            return LookupResult(state: .zoomNotRunning, snapshot: nil)
        }

        let axApp = AXUIElementCreateApplication(zoomApp.processIdentifier)
        guard let windows = childElements(axApp, attribute: kAXWindowsAttribute as CFString),
              !windows.isEmpty
        else {
            return LookupResult(state: .noMeetingWindow, snapshot: nil)
        }

        var scanned = 0
        for window in windows {
            scanned += 1
            guard let outline = findFirstDescendant(window, matching: { roleOf($0) == kAXOutlineRole }) else {
                continue
            }
            let cells = collectCells(under: outline)
            let participants = cells.enumerated().compactMap { index, cell in
                parseCell(cell, index: index)
            }
            logger.debug(
                "participants outline matched (window \(scanned, privacy: .public)/\(windows.count, privacy: .public), cells=\(cells.count, privacy: .public), parsed=\(participants.count, privacy: .public))",
            )
            let snapshot = Snapshot(participants: participants, readAt: now())
            return LookupResult(state: .found(count: participants.count), snapshot: snapshot)
        }

        logger.debug("no participants outline in \(windows.count, privacy: .public) zoom window(s) — panel closed")
        return LookupResult(state: .panelClosed, snapshot: nil)
    }

    // MARK: - Cell parsing

    private static func parseCell(_ cell: AXUIElement, index: Int) -> Participant? {
        let descendants = collectDescendants(cell, maxDepth: 4)

        // Primary name source: first AXStaticText under the cell. Zoom sets the
        // display label on either AXValue or AXTitle depending on build; try both.
        let rawLabel = descendants
            .first { roleOf($0) == kAXStaticTextRole }
            .flatMap { staticText in
                stringAttr(staticText, attribute: kAXValueAttribute as CFString)
                    ?? stringAttr(staticText, attribute: kAXTitleAttribute as CFString)
            } ?? ""

        guard !rawLabel.isEmpty else {
            logger.debug("skipping cell #\(index, privacy: .public): no static-text label")
            return nil
        }

        let parsed = ZoomLabel(rawLabel)
        // "Joined (2)", "Waiting room (1)": a heading of the list, not a person.
        guard !parsed.isHeading else { return nil }
        var micState = MicState.unknown
        var videoState = VideoState.unknown

        for descendant in descendants where roleOf(descendant) == kAXImageRole {
            let description = stringAttr(descendant, attribute: kAXDescriptionAttribute as CFString)
                ?? stringAttr(descendant, attribute: kAXTitleAttribute as CFString)
                ?? ""
            if let state = micStateFromDescription(description) { micState = state }
            if let state = videoStateFromDescription(description) { videoState = state }
        }

        return Participant(
            id: index,
            displayName: parsed.name,
            rawLabel: rawLabel,
            isMe: parsed.isMe,
            isHost: parsed.isHost,
            isCoHost: parsed.isCoHost,
            isGuest: parsed.isGuest,
            isSpeaking: parsed.isSpeaking,
            micState: micState,
            videoState: videoState,
        )
    }

    /// Extracts mic state from an AXImage description (e.g. "Computer audio muted").
    static func micStateFromDescription(_ description: String) -> MicState? {
        let lower = description.lowercased()
        guard lower.contains("audio") else { return nil }
        if lower.contains("telephone") || lower.contains("phone") { return .phone }
        if lower.contains("no audio") { return .noAudio }
        if lower.contains("unmuted") { return .unmuted }
        if lower.contains("muted") { return .muted }
        return nil
    }

    /// Extracts video on/off from an AXImage description (e.g. "Video on" / "Video off").
    static func videoStateFromDescription(_ description: String) -> VideoState? {
        let lower = description.lowercased()
        guard lower.hasPrefix("video ") else { return nil }
        if lower.contains(" off") { return .off }
        if lower.contains(" on") { return .on }
        return nil
    }

    // MARK: - AX traversal helpers

    private static func runningZoom() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { app in
            zoomBundles.contains(app.bundleIdentifier ?? "")
        }
    }

    private static func roleOf(_ element: AXUIElement) -> String {
        stringAttr(element, attribute: kAXRoleAttribute as CFString) ?? ""
    }

    private static func stringAttr(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func childElements(_ element: AXUIElement, attribute: CFString) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? [AXUIElement]
    }

    /// BFS for the first descendant that satisfies `predicate`. Returns `nil` if
    /// the subtree exceeds `maxTraversalDepth` without a match.
    private static func findFirstDescendant(
        _ root: AXUIElement,
        matching predicate: (AXUIElement) -> Bool,
    ) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        while !queue.isEmpty {
            let (element, depth) = queue.removeFirst()
            if depth > 0, predicate(element) { return element }
            guard depth < maxTraversalDepth,
                  let kids = childElements(element, attribute: kAXChildrenAttribute as CFString)
            else { continue }
            for kid in kids { queue.append((kid, depth + 1)) }
        }
        return nil
    }

    /// Collect the outline's participant cells. Accepts both direct `AXCell`
    /// children (current Zoom build) and `AXRow → AXCell` (older / future).
    private static func collectCells(under outline: AXUIElement) -> [AXUIElement] {
        guard let children = childElements(outline, attribute: kAXChildrenAttribute as CFString) else {
            return []
        }
        var cells: [AXUIElement] = []
        for child in children {
            switch roleOf(child) {
            case kAXCellRole:
                cells.append(child)
            case kAXRowRole:
                if let rowKids = childElements(child, attribute: kAXChildrenAttribute as CFString) {
                    cells.append(contentsOf: rowKids.filter { roleOf($0) == kAXCellRole })
                }
            default:
                continue
            }
        }
        return cells
    }

    /// Flat list of descendants up to `maxDepth`, root excluded. Order matches BFS.
    private static func collectDescendants(_ root: AXUIElement, maxDepth: Int) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        while !queue.isEmpty {
            let (element, depth) = queue.removeFirst()
            if depth > 0 { result.append(element) }
            guard depth < maxDepth,
                  let kids = childElements(element, attribute: kAXChildrenAttribute as CFString)
            else { continue }
            for kid in kids { queue.append((kid, depth + 1)) }
        }
        return result
    }
}
