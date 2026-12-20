import AVFoundation
import ApplicationServices
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "permissions-probe")

/// Polls TCC and accessibility permission state for the onboarding wizard
/// and any future Settings health cards.
///
/// All state is read on the main actor so SwiftUI views can observe it directly.
/// The poll loop runs every 500 ms while active; call `stopPolling()` when the
/// view that owns this probe disappears.
@Observable @MainActor
final class PermissionsProbe {
    // MARK: - Public state

    private(set) var microphone: PermissionStatus = .unknown
    private(set) var systemAudio: PermissionStatus = .unknown
    private(set) var accessibility: PermissionStatus = .unknown

    var accessibilityGranted: Bool { accessibility == .granted }

    func status(for kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .microphone: microphone
        case .systemAudio: systemAudio
        case .accessibility: accessibility
        }
    }

    // MARK: - Private

    @ObservationIgnored private var pollTask: Task<Void, Never>?

    // MARK: - Lifecycle

    func startPolling() {
        guard pollTask == nil else { return }
        refresh()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { break }
                await MainActor.run { self?.refresh() }
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Performs one immediate check of all permissions and updates published state.
    /// No check shows a consent dialog.
    func refresh() {
        microphone = PermissionsCatalog.microphoneStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        systemAudio = PermissionsCatalog.systemAudioStatus(preflightResult: systemAudioPreflight())
        accessibility = PermissionsCatalog.accessibilityStatus(isTrusted: checkAccessibility())
        logger.debug(
            "permissions mic=\(String(describing: self.microphone), privacy: .public) sysaudio=\(String(describing: self.systemAudio), privacy: .public) ax=\(String(describing: self.accessibility), privacy: .public)"
        )
    }

    // MARK: - Private checks

    /// There is no public API to read the System Audio Recording state without
    /// creating a tap, and creating a tap shows the prompt. `TCCAccessPreflight`
    /// reads the state only. It is a private symbol, so it is looked up at run
    /// time and the result is `nil` (state unknown) if it is missing.
    private static let audioCapturePreflight: (@convention(c) (CFString, CFDictionary?) -> Int32)? = {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
        // The handle stays open on purpose. The symbol is used until the app quits.
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(handle, "TCCAccessPreflight")
        else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()

    /// Result of the preflight, or `nil` when it is not available.
    @ObservationIgnored var systemAudioPreflight: () -> Int32? = {
        PermissionsProbe.audioCapturePreflight?("kTCCServiceAudioCapture" as CFString, nil)
    }

    /// `AXIsProcessTrustedWithOptions(nil)` returns the current trusted state
    /// without prompting or opening the System Settings pane.
    private func checkAccessibility() -> Bool {
        AXIsProcessTrustedWithOptions(nil as CFDictionary?)
    }
}
