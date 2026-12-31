import Testing
@testable import TranscribeerApp

struct HotkeyValidationTests {
    @Test("Valid or empty shortcuts have no error", arguments: ["", "cmd+shift+t", "ctrl+opt+k", "cmd+1"])
    func valid(input: String) {
        #expect(HotkeySettingsView.validationMessage(for: input) == nil)
    }

    @Test("Invalid shortcuts get an error that names the input", arguments: ["cmd+shift+", "hyper+t", "cmd+tt"])
    func invalid(input: String) {
        let message = HotkeySettingsView.validationMessage(for: input)
        #expect(message?.contains(input) == true)
    }
}
