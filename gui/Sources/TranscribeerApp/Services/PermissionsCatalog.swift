import AVFoundation
import Foundation

/// State of one macOS privacy permission, as far as the app can tell without
/// showing a prompt.
enum PermissionStatus: Equatable {
    case granted
    case denied
    /// The user has not been asked yet.
    case notDetermined
    /// The app cannot read the state. Do not claim granted or denied.
    case unknown
}

enum PermissionKind: CaseIterable {
    case microphone
    case systemAudio
    case accessibility
}

/// One row of the onboarding permissions card.
struct PermissionRequirement: Equatable, Identifiable {
    let kind: PermissionKind
    let icon: String
    let title: String
    let description: String
    /// `false` when the app works without it and only one feature needs it.
    let isRequired: Bool
    /// Deep link to the System Settings pane that holds the switch.
    let settingsURL: String

    var id: PermissionKind { kind }
}

/// The permissions the app really needs, and how to read their state.
///
/// Capture uses a Core Audio process tap and `AVAudioEngine`. That needs
/// Microphone and "System Audio Recording Only". It does not need Screen
/// Recording, so Screen Recording is not in this list.
enum PermissionsCatalog {
    private static let securityPane = "x-apple.systempreferences:com.apple.preference.security?"

    static let requirements: [PermissionRequirement] = [
        PermissionRequirement(
            kind: .microphone,
            icon: "mic.fill",
            title: "Microphone",
            description: "Required to record your voice.",
            isRequired: true,
            settingsURL: securityPane + "Privacy_Microphone"
        ),
        PermissionRequirement(
            kind: .systemAudio,
            icon: "speaker.wave.2.fill",
            title: "System Audio Recording",
            description: "Required to record the other side of a call. "
                + "Look for \"System Audio Recording Only\" in the list.",
            isRequired: true,
            settingsURL: securityPane + "Privacy_AudioCapture"
        ),
        PermissionRequirement(
            kind: .accessibility,
            icon: "accessibility",
            title: "Accessibility",
            description: "Optional. Reads the Zoom meeting title and participants.",
            isRequired: false,
            settingsURL: securityPane + "Privacy_Accessibility"
        ),
    ]

    static func requirement(for kind: PermissionKind) -> PermissionRequirement? {
        requirements.first { $0.kind == kind }
    }

    // MARK: - Status mapping

    static func microphoneStatus(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }

    /// Map the result of `TCCAccessPreflight` for the audio-capture service.
    /// `nil` means the check is not available on this system.
    static func systemAudioStatus(preflightResult: Int32?) -> PermissionStatus {
        switch preflightResult {
        case 0: .granted
        case 1: .denied
        case .some: .notDetermined
        case .none: .unknown
        }
    }

    static func accessibilityStatus(isTrusted: Bool) -> PermissionStatus {
        isTrusted ? .granted : .denied
    }
}
