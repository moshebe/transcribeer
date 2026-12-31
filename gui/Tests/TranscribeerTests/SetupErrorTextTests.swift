import Testing
@testable import TranscribeerApp

struct SetupErrorTextTests {
    @Test func summaryKeyErrorPointsToSummarizationSettings() {
        let text = SummarizationError.missingAPIKey("openai", "OPENAI_API_KEY").errorDescription ?? ""
        #expect(text == "openai API key missing — add it in Settings → Summarization or set $OPENAI_API_KEY.")
    }

    @Test func summaryKeyErrorWithoutEnvVar() {
        let text = SummarizationError.missingAPIKey("gemini", "").errorDescription ?? ""
        #expect(text == "gemini API key missing — add it in Settings → Summarization.")
    }

    @Test(arguments: [
        (CaptureService.DeviceKind.input, "microphone"),
        (.output, "output device"),
    ])
    func missingDeviceNamesTheRoleNotTheUID(kind: CaptureService.DeviceKind, device: String) {
        let text = CaptureService.missingDeviceMessage(kind)
        #expect(text.hasPrefix("The selected \(device) is not connected."))
        #expect(text.contains("Settings → Audio"))
    }
}
