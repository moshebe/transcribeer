import Foundation

/// User-facing errors of the tinyasr backend. Shown in alerts through
/// `errorDescription`, so each message says what to do next.
public enum TinyASRError: LocalizedError, Equatable {
    case unsupportedLanguage(String)
    case downloadFailed(file: String, detail: String)
    case checksumMismatch(file: String)
    case installFailed(file: String, detail: String)
    case modelLoadFailed(String)
    case recognitionFailed(String)
    case audioUnreadable(file: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedLanguage(code):
            "TinyASR has no model for the language \"\(code)\". "
                + "Select English or Hebrew, or switch to Local (WhisperKit) in Settings → Transcription."
        case let .downloadFailed(file, detail):
            "Could not download the TinyASR file \(file): \(detail). "
                + "Check the network connection and try again."
        case let .checksumMismatch(file):
            "The downloaded TinyASR file \(file) is damaged. Try again; the file is downloaded again."
        case let .installFailed(file, detail):
            "Could not install the TinyASR file \(file): \(detail)."
        case let .modelLoadFailed(detail):
            "Could not load the TinyASR model: \(detail). "
                + "The app removed the files. Try again to download them again."
        case let .recognitionFailed(detail):
            "TinyASR could not transcribe this recording: \(detail)."
        case let .audioUnreadable(file, detail):
            "Could not read the audio file \(file): \(detail)."
        }
    }
}
