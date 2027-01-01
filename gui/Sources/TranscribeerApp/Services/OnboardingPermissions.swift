import AppKit
import AVFoundation
import CaptureCore
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "onboarding-permissions")

// MARK: - Source

/// Reads and asks for the permissions the setup needs. The live one is
/// `PermissionsProbe`; tests and pictures use a fake, so they never cause a
/// macOS prompt.
@MainActor
protocol OnboardingPermissionSource: AnyObject {
    func status(for kind: PermissionKind) -> PermissionStatus
    func startWatching()
    func stopWatching()
    /// Show the macOS prompt, or open System Settings when the user said no.
    func request(_ kind: PermissionKind) async
}

extension PermissionsProbe: OnboardingPermissionSource {
    func startWatching() { startPolling() }
    func stopWatching() { stopPolling() }

    func request(_ kind: PermissionKind) async {
        switch (kind, status(for: kind)) {
        case (.microphone, .notDetermined):
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case (.systemAudio, .notDetermined), (.systemAudio, .unknown):
            await Self.askForSystemAudio()
        default:
            openSettings(for: kind)
        }
        refresh()
    }

    /// macOS has no call that only asks for System Audio Recording. Making a
    /// process tap asks, so make one and remove it at once.
    private static func askForSystemAudio() async {
        let capture = SystemAudioCapture()
        do {
            _ = try await capture.bufferStream()
        } catch {
            logger.info("system audio request: \(error.localizedDescription, privacy: .private)")
        }
        capture.finishStream()
        await capture.stop()
    }

    private func openSettings(for kind: PermissionKind) {
        guard let link = PermissionsCatalog.requirement(for: kind)?.settingsURL,
              let url = URL(string: link)
        else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Advice

/// What the permissions step says about one permission in one state.
struct PermissionAdvice: Equatable {
    let title: String
    /// One sentence on why, shown before macOS asks.
    let reason: String
    let statusText: String
    /// `nil` when there is nothing to do.
    let actionTitle: String?
    /// For a refused permission: what does not work and how to turn it on.
    let fallback: String?
    let isGranted: Bool
}

enum OnboardingPermissionAdvice {
    /// The setup asks only for these. Accessibility only adds the Zoom
    /// meeting title, so it stays in Settings.
    static let kinds: [PermissionKind] = [.microphone, .systemAudio]

    static func advice(for kind: PermissionKind, status: PermissionStatus) -> PermissionAdvice {
        let granted = status == .granted
        return PermissionAdvice(
            title: title(kind),
            reason: reason(kind),
            statusText: statusText(status),
            actionTitle: actionTitle(status),
            fallback: status == .denied ? fallback(kind) : nil,
            isGranted: granted
        )
    }

    static func title(_ kind: PermissionKind) -> String {
        switch kind {
        case .microphone: "Microphone"
        case .systemAudio: "Meeting audio"
        case .accessibility: "Meeting titles"
        }
    }

    static func reason(_ kind: PermissionKind) -> String {
        switch kind {
        case .microphone:
            "Records your voice. Audio stays on this Mac."
        case .systemAudio:
            "Records the other people in a call from your Mac's sound. It does not record your screen."
        case .accessibility:
            "Reads the Zoom meeting title and the names of the people in it."
        }
    }

    private static func statusText(_ status: PermissionStatus) -> String {
        switch status {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .notDetermined, .unknown: "Not asked yet"
        }
    }

    private static func actionTitle(_ status: PermissionStatus) -> String? {
        switch status {
        case .granted: nil
        case .denied: "Open System Settings"
        case .notDetermined, .unknown: "Allow…"
        }
    }

    /// The setup goes on without the permission; this says what is lost.
    static func fallback(_ kind: PermissionKind) -> String {
        switch kind {
        case .microphone:
            "Without it, Transcribeer cannot record your voice. To turn it on later, open "
                + "System Settings > Privacy & Security > Microphone and turn on Transcribeer."
        case .systemAudio:
            "Without it, only your microphone is recorded, so the other side of a call is lost. "
                + "To turn it on later, open System Settings > Privacy & Security > "
                + "Screen & System Audio Recording and turn on Transcribeer under System Audio Recording Only."
        case .accessibility:
            "Without it, recordings get a date as their title. To turn it on later, open "
                + "System Settings > Privacy & Security > Accessibility."
        }
    }
}
