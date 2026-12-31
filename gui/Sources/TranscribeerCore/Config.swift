import Foundation

/// Settings the transcription code in this module reads. The app builds one from its own config for each run.
public struct AppConfig: Equatable, Sendable {
    public var language: String = "auto"
    public var whisperModel: String = "openai_whisper-large-v3_turbo"
    public var whisperModelRepo: String = ""
    public var diarization: String = "pyannote"
    public var numSpeakers: Int = 0
    public var audio = AudioSettings()

    public init() {}

    public struct AudioSettings: Equatable, Sendable {
        public var selfLabel: String = "You"
        public var otherLabel: String = "Them"
        public var diarizeMicMultiuser: Bool = false

        public init() {}
    }

    public static let modelsDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".transcribeer/models", isDirectory: true)
    }()
}
