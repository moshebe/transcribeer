import Foundation
import Testing
@testable import TranscribeerApp

/// User-facing error texts say what to do next and show no internal values.
struct ErrorMessageTests {
    @Test("A damaged download shows no hash values and says to try again")
    func damagedDownload() {
        let text = HebrewModelDownloadError.sha256Mismatch(expected: "abc123", got: "def456")
            .errorDescription ?? ""
        #expect(text == "The download is damaged. Try again.")
        #expect(!text.contains("abc123"))
    }

    @Test("A failed unpack shows no tar exit code and says what to do")
    func failedUnpack() {
        let text = HebrewModelDownloadError.extractionFailed(exitCode: 2, stderr: "tar: bad header")
            .errorDescription ?? ""
        #expect(!text.contains("tar"))
        #expect(!text.contains("2"))
        #expect(text.contains("try again"))
    }

    @Test("A model that did not load gives a next step")
    func modelNotLoaded() {
        let text = TranscriptionError.modelNotLoaded.errorDescription ?? ""
        #expect(text.contains("Try again"))
        #expect(text.contains("Settings → Transcription"))
    }
}
