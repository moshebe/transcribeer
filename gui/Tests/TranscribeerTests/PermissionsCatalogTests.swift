import AVFoundation
import Testing
@testable import TranscribeerApp

struct PermissionsCatalogTests {
    private func requirement(_ kind: PermissionKind) throws -> PermissionRequirement {
        try #require(PermissionsCatalog.requirements.first { $0.kind == kind })
    }

    @Test("The card lists Microphone, System Audio Recording and Accessibility, once each")
    func listsTheRealPermissions() {
        #expect(PermissionsCatalog.requirements.map(\.kind) == [.microphone, .systemAudio, .accessibility])
        #expect(Set(PermissionsCatalog.requirements.map(\.kind)).count == PermissionKind.allCases.count)
    }

    @Test("Nothing in the card points at Screen Recording")
    func noScreenRecording() {
        for item in PermissionsCatalog.requirements {
            #expect(!item.settingsURL.contains("ScreenCapture"), "\(item.title) links to Screen Recording")
            #expect(!item.title.localizedCaseInsensitiveContains("screen"))
            #expect(!item.description.localizedCaseInsensitiveContains("screen"))
        }
    }

    @Test(
        "Each permission opens its own System Settings pane",
        arguments: [
            (PermissionKind.microphone, "Privacy_Microphone"),
            (.systemAudio, "Privacy_AudioCapture"),
            (.accessibility, "Privacy_Accessibility"),
        ]
    )
    func settingsLinks(kind: PermissionKind, pane: String) throws {
        let url = try requirement(kind).settingsURL
        #expect(url == "x-apple.systempreferences:com.apple.preference.security?\(pane)")
        #expect(URL(string: url) != nil)
    }

    @Test("Capture needs Microphone and System Audio. Accessibility is optional")
    func requiredFlags() throws {
        #expect(try requirement(.microphone).isRequired)
        #expect(try requirement(.systemAudio).isRequired)
        #expect(try !requirement(.accessibility).isRequired)
    }

    @Test(
        "Microphone status maps from the AVFoundation status",
        arguments: [
            (AVAuthorizationStatus.authorized, PermissionStatus.granted),
            (.denied, .denied),
            (.restricted, .denied),
            (.notDetermined, .notDetermined),
        ]
    )
    func microphoneMapping(input: AVAuthorizationStatus, expected: PermissionStatus) {
        #expect(PermissionsCatalog.microphoneStatus(input) == expected)
    }

    @Test(
        "System audio status maps from the preflight result",
        arguments: [
            (Int32?.some(0), PermissionStatus.granted),
            (.some(1), .denied),
            (.some(2), .notDetermined),
            (nil, .unknown),
        ]
    )
    func systemAudioMapping(result: Int32?, expected: PermissionStatus) {
        #expect(PermissionsCatalog.systemAudioStatus(preflightResult: result) == expected)
    }

    @Test("Accessibility status follows the trusted flag")
    func accessibilityMapping() {
        #expect(PermissionsCatalog.accessibilityStatus(isTrusted: true) == .granted)
        #expect(PermissionsCatalog.accessibilityStatus(isTrusted: false) == .denied)
    }
}
