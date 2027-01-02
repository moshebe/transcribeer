import Foundation

/// One page of the Settings window, in sidebar order.
enum SettingsPage: String, CaseIterable, Identifiable {
    case pipeline
    case audio
    case transcription
    case summarization
    case prompts
    case people
    case hotkeys
    case integrations
    case storage
    case usage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pipeline: "Pipeline"
        case .audio: "Audio"
        case .transcription: "Transcription"
        case .summarization: "Summarization"
        case .prompts: "Prompts"
        case .people: "People"
        case .hotkeys: "Hotkeys"
        case .integrations: "Integrations"
        case .storage: "Storage"
        case .usage: "Usage"
        }
    }

    /// One line under the page title: what the user does on this page.
    var subtitle: String {
        switch self {
        case .pipeline: "What happens when a meeting starts and after it ends."
        case .audio: "Microphone, system audio and speaker names."
        case .transcription: "The engine, language and models that make the transcript."
        case .summarization: "The AI service and model that write the summary."
        case .prompts: "Instructions that tell the AI how to write a summary."
        case .people: "Names in every meeting. Rename a person, or join two entries of one person."
        case .hotkeys: "Keyboard shortcuts that work in every app."
        case .integrations: "Where notes, subtitles and AI assistants get your meetings."
        case .storage: "What happens to old recordings on this Mac."
        case .usage: "Hours, runs and estimated cost of transcripts and summaries."
        }
    }

    var symbol: String {
        switch self {
        case .pipeline: "bolt"
        case .audio: "speaker.wave.2"
        case .transcription: "waveform"
        case .summarization: "text.badge.checkmark"
        case .prompts: "text.bubble"
        case .people: "person.2"
        case .hotkeys: "keyboard"
        case .integrations: "link"
        case .storage: "internaldrive"
        case .usage: "chart.bar"
        }
    }
}

/// Why the Settings window opens. A link in the app names the page it is
/// about, so the user does not have to look for it.
enum SettingsDestination: Equatable {
    /// The page the user saw last: the menu, the toolbar gear and ⌘,.
    case lastPage
    /// "Edit Profiles…" next to a summary: the Prompts page, with that profile.
    case editProfiles(selected: String?)
    /// "Change" on the queue screen: how many jobs run at once.
    case concurrencyLimits
    /// A notice about a transcription model.
    case transcriptionModels
    /// The warning about a silent microphone on the recording page.
    case microphone
    /// "Change" on the recording page: what runs after Stop.
    case afterRecording
    /// "Edit People…" in the filter and on the meeting page.
    case people

    var page: SettingsPage? {
        switch self {
        case .lastPage: nil
        case .editProfiles: .prompts
        case .concurrencyLimits: .pipeline
        case .transcriptionModels: .transcription
        case .microphone: .audio
        case .afterRecording: .pipeline
        case .people: .people
        }
    }

    var promptProfile: String? {
        if case let .editProfiles(selected) = self { return selected }
        return nil
    }
}
