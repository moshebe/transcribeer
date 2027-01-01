import Foundation

/// The words of the recording page. Pure, so tests can read them.
enum RecordingPageText {
    /// Which capture stream a row shows.
    enum Source: CaseIterable {
        case microphone
        case system

        var title: String {
            switch self {
            case .microphone: "You"
            case .system: "The other side"
            }
        }

        var meterLabel: String {
            switch self {
            case .microphone: "Microphone level"
            case .system: "Meeting audio level"
            }
        }
    }

    /// Elapsed time as "12:47" or "1:02:47".
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = total / 60 % 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// Elapsed time for VoiceOver: "12 minutes, 47 seconds".
    static func spokenElapsed(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        return formatter.string(from: max(0, seconds.rounded(.down))) ?? elapsed(seconds)
    }

    static func status(_ status: SourceLevelStatus, source: Source) -> String {
        switch status {
        case .good: "Good level"
        case .quiet: source == .microphone ? "Low level" : "Quiet"
        case .silent: "No sound"
        case .notSaved: "Not saved"
        }
    }

    /// Title and detail of the warning under the meters. Nil when the source
    /// needs no action.
    static func warning(_ status: SourceLevelStatus, source: Source) -> (title: String, detail: String)? {
        switch (status, source) {
        case (.silent, .microphone):
            (
                "No sound from your microphone.",
                "Check that the mic is not muted and the MacBook lid is open. The recording continues."
            )
        case (.silent, .system):
            (
                "No sound from the other side.",
                "This is normal when everybody is in the room with you. In a call, check the output device "
                    + "and the permission to record system audio. The recording continues."
            )
        case (.notSaved, .microphone):
            (
                "Your voice cannot be saved.",
                "Transcribeer cannot write the microphone audio to the disk. "
                    + "Check that the sessions drive is connected and has free space."
            )
        case (.notSaved, .system):
            (
                "The other side cannot be saved.",
                "Transcribeer cannot write the meeting audio to the disk. "
                    + "Check that the sessions drive is connected and has free space."
            )
        case (.good, _), (.quiet, _):
            nil
        }
    }

    /// What happens after Stop, from the settings.
    static func plan(config: AppConfig) -> String {
        if config.promptOnStop {
            return "After you stop, Transcribeer asks what to do with the recording."
        }
        // The same words as the session page, so the user knows what leaves the Mac.
        let transcription = SessionProvenance.place(transcriptionBackend: config.transcriptionBackend)
        let summary = SessionProvenance.place(summaryBackend: config.llmBackend)
        return switch config.pipelineMode {
        case "record-only": "After you stop, the recording is saved. Nothing else runs."
        case "record+transcribe": "After you stop: transcribe \(transcription)."
        default: "After you stop: transcribe \(transcription), then summarize \(summary)."
        }
    }
}
