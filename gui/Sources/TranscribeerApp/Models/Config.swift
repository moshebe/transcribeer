import Foundation
import os
import TOMLDecoder
import TranscribeerSessions

/// Mirrors ~/.transcribeer/config.toml.
struct AppConfig: Equatable {
    var language: String = "auto"
    /// Selected transcription backend (`whisperkit`, `openai`, `gemini`).
    /// Mirrors `TranscriptionBackend`; stored as the raw string so config.toml
    /// stays human-readable.
    var transcriptionBackend: String = "whisperkit"
    var whisperModel: String = "openai_whisper-large-v3_turbo"
    var whisperModelRepo: String = ""
    /// Cloud model used when `transcriptionBackend == "openai"`. `whisper-1`
    /// is the only OpenAI audio model that returns segment-level timestamps.
    var openaiTranscriptionModel: String = "whisper-1"
    /// Cloud model used when `transcriptionBackend == "gemini"`. Must accept
    /// audio inputs and support structured JSON output (Gemini 2.5+).
    var geminiTranscriptionModel: String = "gemini-2.5-flash"
    /// Model used when `transcriptionBackend == "gemini_subscription"`.
    /// `default` lets the Antigravity CLI select the model.
    var geminiSubscriptionModel: String = AntigravityCLI.defaultModelName
    var diarization: String = "pyannote"
    var numSpeakers: Int = 0
    var llmBackend: String = "ollama"
    var llmModel: String = "llama3"
    var ollamaHost: String = "http://localhost:11434"
    /// Make `outline.json` after each summary, in one more AI call with the
    /// summary's service (`SessionOutlineWriter`). The same call writes the
    /// sidebar description. `[summarization]` `outline`.
    var outlineEnabled: Bool = true
    var sessionsDir: String = SessionsLocation.defaultPath
    var pipelineMode: String = "record+transcribe+summarize"
    var meetingAutoRecord: Bool = false
    var meetingAutoRecordDelay: Int = 5
    /// Bundle IDs of apps that trigger auto-record when a meeting is detected.
    /// Apps outside this set still fire a notification but do not auto-start.
    /// Default: Zoom only — prevents Slack huddles, browser-based meetings, etc.
    /// from auto-recording unless the user opts in.
    var meetingAutoRecordApps: Set<String> = ["us.zoom.xos"]
    /// Read meeting topic and participant list from the Zoom app via
    /// Accessibility while a recording is in progress. Covers both enrichments
    /// as a single on/off switch — disabling skips the AX walks entirely.
    var zoomEnricherEnabled: Bool = true
    /// Upper bound on how many participants we will observe and persist for a
    /// meeting. Large meetings (classrooms, town halls, webinars) would fill
    /// `meta.json` with churn that isn't useful for per-speaker transcription,
    /// so we skip collection entirely while the observed count exceeds this.
    /// Values `<= 0` disable participant capture.
    var maxMeetingParticipants: Int = 10
    /// Match each recording to an event in the macOS calendar store (EventKit)
    /// and save its title and attendees in `meta.json`. Off by default: it
    /// reads personal data and needs calendar access.
    var calendarEnricherEnabled: Bool = false
    /// Calendar titles to search. Empty = all calendars.
    var calendarNames: [String] = []
    var promptOnStop: Bool = false
    /// Hold a power assertion while recording so the display (and the
    /// system) does not idle-sleep mid-meeting.
    var keepScreenAwakeWhileRecording: Bool = true
    /// Warn before summarizing recordings longer than this many minutes.
    /// 0 = disabled (Track 4.5).
    var longRecordingThresholdMinutes: Int = 30
    /// How many jobs run at once in each lane (`[pipeline]` `*_at_once`).
    var concurrency = ConcurrencyLimits()
    /// When true, a daily background job processes the previous day's
    /// recordings (transcribe + summarize) at `scheduledTranscriptionHour`.
    var scheduledTranscriptionEnabled: Bool = false
    /// Hour-of-day (0–23, local time) the scheduled job fires. Default 3 AM.
    var scheduledTranscriptionHour: Int = 3
    /// Global hotkey to open/activate the app from any context.
    /// Encoded as e.g. `"cmd+shift+t"`. Empty string disables the hotkey.
    var openAppHotkey: String = "cmd+shift+t"
    var audio = AudioSettings()
    /// Minutes of inactivity before the loaded WhisperKit model is auto-unloaded. 0 = never.
    var idleUnloadMinutes: Int = 10
    /// When true, `ResourceGovernor` always returns the full-performance budget regardless
    /// of thermal state, power mode, or memory pressure. The banner is also suppressed.
    var disableReducedPerformanceMode: Bool = false
    // MARK: Language-specific model routing (Track 2.2)
    /// WhisperKit model used when `language == "he"`. Defaults to the recommended ivrit.ai turbo.
    var hebrewWhisperModel: String = "ivrit-ai_whisper-large-v3-turbo"
    /// Custom HuggingFace repo for the Hebrew model. Empty = use local HebrewModelDownloader cache.
    var hebrewWhisperModelRepo: String = ""
    /// WhisperKit model used when `language == "en"`. Defaults to the recommended OpenAI turbo.
    var englishWhisperModel: String = "openai_whisper-large-v3_turbo"
    /// Custom HuggingFace repo for the English model. Empty = use argmaxinc/whisperkit-coreml.
    var englishWhisperModelRepo: String = ""

    // MARK: - Integrations (Track 4.4)

    struct IntegrationsConfig: Equatable {
        var obsidianEnabled: Bool = false
        var obsidianVaultPath: String = ""
        var clipboardCopySummary: Bool = false
        var clipboardCopyTranscript: Bool = false
        var exportFormats: [String] = []
        /// Mirror each session's summary + transcript as Markdown notes here.
        var exportFolderEnabled: Bool = false
        var exportFolderPath: String = ""
        /// Also copy the recording's audio, making the folder a backup.
        var exportIncludeAudio: Bool = false
        /// Keep `index.jsonl`, `AGENTS.md` and `CLAUDE.md` in the sessions
        /// folder for AI agents (`SessionIndexWriter`).
        var agentIndexEnabled: Bool = true
    }

    var integrations: IntegrationsConfig = .init()

    // MARK: - Retention

    /// Opt-in clean-up of old sessions. Summaries, notes and metadata are
    /// always kept; the user picks which heavier or more sensitive files go.
    struct RetentionSettings: Equatable {
        var enabled: Bool = false
        var days: Int = 30
        var deleteAudio: Bool = true
        var deleteTranscript: Bool = false
    }

    var retention = RetentionSettings()

    /// The optional monthly limit on paid runs (`Config+Usage.swift`).
    var usage = UsageSettings()

    var expandedSessionsDir: String {
        (sessionsDir as NSString).expandingTildeInPath
    }

    struct AudioSettings: Equatable {
        var inputDeviceUID: String = ""
        var outputDeviceUID: String = ""
        var aec: Bool = false
        var selfLabel: String = "You"
        var otherLabel: String = "Them"
        /// Optional ffmpeg binary path used by the audio-processing backend.
        /// Empty means auto-detect from PATH / common Homebrew locations.
        var ffmpegPath: String = ""
        var diarizeMicMultiuser: Bool = false
    }
}

// MARK: - TOML file structures for decoding
//
// Optional booleans here intentionally distinguish "absent" from "present and
// false" during TOML decoding so we can fall back to the AppConfig default.
// swiftlint:disable discouraged_optional_boolean

struct TOMLFile: Decodable {
    var pipeline: PipelineSection?
    var transcription: TranscriptionSection?
    var summarization: SummarizationSection?
    var paths: PathsSection?
    var audio: AudioSection?
    var integrations: IntegrationsSection?
    var retention: RetentionSection?
    var usage: UsageSection?
}

struct PipelineSection: Decodable {
    var mode: String?
    var meeting_auto_record: Bool?
    var meeting_auto_record_delay: Int?
    var meeting_auto_record_apps: [String]?
    var zoom_enricher_enabled: Bool?
    var max_meeting_participants: Int?
    var calendar_enricher_enabled: Bool?
    var calendar_names: [String]?
    var scheduled_transcription_enabled: Bool?
    var scheduled_transcription_hour: Int?
    var prompt_on_stop: Bool?
    var keep_screen_awake_while_recording: Bool?
    var long_recording_threshold_minutes: Int?
    var open_app_hotkey: String?
    var api_transcriptions_at_once: Int?
    var api_summaries_at_once: Int?
    var subscription_transcriptions_at_once: Int?
    var subscription_summaries_at_once: Int?
}

struct TranscriptionSection: Decodable {
    var language: String?
    var backend: String?
    var model: String?
    var model_repo: String?
    var openai_model: String?
    var gemini_model: String?
    var gemini_subscription_model: String?
    var diarization: String?
    var num_speakers: Int?
    var idle_unload_minutes: Int?
    var disable_reduced_performance_mode: Bool?
    // Track 2.2 — language-specific model routing
    var hebrew_model: String?
    var hebrew_model_repo: String?
    var english_model: String?
    var english_model_repo: String?
}

struct SummarizationSection: Decodable {
    var backend: String?
    var model: String?
    var ollama_host: String?
    var prompt_on_stop: Bool?
    var outline: Bool?
}

struct PathsSection: Decodable {
    var sessions_dir: String?
}

struct AudioSection: Decodable {
    var input_device_uid: String?
    var output_device_uid: String?
    var aec: Bool?
    var self_label: String?
    var other_label: String?
    var ffmpeg_path: String?
    var diarize_mic_multiuser: Bool?
}

struct IntegrationsSection: Decodable {
    var obsidian_enabled: Bool?
    var obsidian_vault_path: String?
    var clipboard_copy_summary: Bool?
    var clipboard_copy_transcript: Bool?
    var export_folder_enabled: Bool?
    var export_folder_path: String?
    var export_formats: [String]?
    var export_include_audio: Bool?
    var agent_index: Bool?
}

struct RetentionSection: Decodable {
    var enabled: Bool?
    var days: Int?
    var delete_audio: Bool?
    var delete_transcript: Bool?
}

// swiftlint:enable discouraged_optional_boolean

// MARK: - Cloud model

extension AppConfig {
    /// The model setting of a cloud transcription backend.
    func cloudTranscriptionModel(for backend: TranscriptionBackend) -> String {
        switch backend {
        case .openai: openaiTranscriptionModel
        case .geminiSubscription: geminiSubscriptionModel
        case .gemini, .whisperkit, .tinyasr, .speechAnalyzer: geminiTranscriptionModel
        }
    }
}

// MARK: - Load / Save

extension AppConfig {
    /// Migrate legacy short model names (e.g. `"large-v3-turbo"`) to the
    /// canonical WhisperKit identifiers that match the HuggingFace repo folders.
    /// WhisperKit resolves models via glob on the folder name, so the hyphenated
    /// legacy names match nothing and throw `modelsUnavailable`.
    static func canonicalWhisperModel(_ name: String) -> String {
        switch name {
        case "tiny": "openai_whisper-tiny"
        case "base": "openai_whisper-base"
        case "small": "openai_whisper-small"
        case "medium": "openai_whisper-medium"
        case "large-v2": "openai_whisper-large-v2"
        case "large-v3": "openai_whisper-large-v3"
        case "large-v3-turbo", "large-v3_turbo", "openai_whisper-large-v3-turbo": "openai_whisper-large-v3_turbo"
        default: name
        }
    }
}

enum ConfigManager {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "config")

    static let configPath: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".transcribeer/config.toml")
    }()

    static func load(from path: URL = configPath) -> AppConfig {
        var cfg = AppConfig()
        guard FileManager.default.fileExists(atPath: path.path) else { return cfg }
        let data: Data
        let toml: TOMLFile
        do {
            data = try Data(contentsOf: path)
        } catch {
            logger.error("config read failed: \(error.localizedDescription, privacy: .public)")
            return cfg
        }
        do {
            toml = try TOMLDecoder().decode(TOMLFile.self, from: data)
        } catch {
            logger.error("config parse failed, using defaults: \(error.localizedDescription, privacy: .public)")
            backUpUnreadable(data, of: path)
            return cfg
        }

        if let pipeline = toml.pipeline { applyPipeline(pipeline, to: &cfg) }
        if let transcription = toml.transcription { applyTranscription(transcription, to: &cfg) }
        if let summarization = toml.summarization { applySummarization(summarization, to: &cfg) }
        if let paths = toml.paths { applyPaths(paths, to: &cfg) }
        if let audio = toml.audio { applyAudio(audio, to: &cfg) }
        if let integrations = toml.integrations { applyIntegrations(integrations, to: &cfg) }
        if let retention = toml.retention { applyRetention(retention, to: &cfg) }
        if let usage = toml.usage { applyUsage(usage, to: &cfg) }
        return cfg
    }

    /// Map a stored auto-record bundle ID to its current value. Older builds
    /// listed Slack as `com.slack.Slack`, which no Slack release uses; the real
    /// bundle ID is `com.tinyspeck.slackmacgap`.
    static func migratedMeetingAppBundleID(_ bundleID: String) -> String {
        bundleID == "com.slack.Slack" ? MeetingDetector.slackBundleID : bundleID
    }

    private static func applyPipeline(_ s: PipelineSection, to cfg: inout AppConfig) {
        cfg.pipelineMode = s.mode ?? cfg.pipelineMode
        cfg.meetingAutoRecord = s.meeting_auto_record ?? cfg.meetingAutoRecord
        if let delay = s.meeting_auto_record_delay, delay >= 0 {
            cfg.meetingAutoRecordDelay = delay
        }
        if let apps = s.meeting_auto_record_apps {
            cfg.meetingAutoRecordApps = Set(apps.map(migratedMeetingAppBundleID))
        }
        if let maxParticipants = s.max_meeting_participants {
            cfg.maxMeetingParticipants = maxParticipants
        }
        cfg.zoomEnricherEnabled = s.zoom_enricher_enabled ?? cfg.zoomEnricherEnabled
        cfg.calendarEnricherEnabled = s.calendar_enricher_enabled ?? cfg.calendarEnricherEnabled
        cfg.calendarNames = s.calendar_names ?? cfg.calendarNames
        cfg.scheduledTranscriptionEnabled =
            s.scheduled_transcription_enabled ?? cfg.scheduledTranscriptionEnabled
        if let hour = s.scheduled_transcription_hour, (0...23).contains(hour) {
            cfg.scheduledTranscriptionHour = hour
        }
        // nil in TOML → keep default "cmd+shift+t"; present empty string → disabled
        if let hotkey = s.open_app_hotkey {
            cfg.openAppHotkey = hotkey
        }
        cfg.promptOnStop = s.prompt_on_stop ?? cfg.promptOnStop
        cfg.keepScreenAwakeWhileRecording =
            s.keep_screen_awake_while_recording ?? cfg.keepScreenAwakeWhileRecording
        if let threshold = s.long_recording_threshold_minutes, threshold >= 0 {
            cfg.longRecordingThresholdMinutes = threshold
        }
        cfg.concurrency = ConcurrencyLimits(
            apiTranscriptions: s.api_transcriptions_at_once ?? cfg.concurrency.apiTranscriptions,
            apiSummaries: s.api_summaries_at_once ?? cfg.concurrency.apiSummaries,
            subscriptionTranscriptions: s.subscription_transcriptions_at_once
                ?? cfg.concurrency.subscriptionTranscriptions,
            subscriptionSummaries: s.subscription_summaries_at_once ?? cfg.concurrency.subscriptionSummaries,
        ).clamped
    }

    private static func applyTranscription(_ s: TranscriptionSection, to cfg: inout AppConfig) {
        cfg.language = s.language ?? cfg.language
        cfg.transcriptionBackend = s.backend ?? cfg.transcriptionBackend
        cfg.whisperModel = s.model.map(AppConfig.canonicalWhisperModel) ?? cfg.whisperModel
        cfg.whisperModelRepo = s.model_repo ?? cfg.whisperModelRepo
        cfg.openaiTranscriptionModel = s.openai_model ?? cfg.openaiTranscriptionModel
        cfg.geminiTranscriptionModel = s.gemini_model ?? cfg.geminiTranscriptionModel
        cfg.geminiSubscriptionModel = s.gemini_subscription_model ?? cfg.geminiSubscriptionModel
        cfg.diarization = s.diarization ?? cfg.diarization
        cfg.numSpeakers = s.num_speakers ?? cfg.numSpeakers
        if let minutes = s.idle_unload_minutes, minutes >= 0 {
            cfg.idleUnloadMinutes = minutes
        }
        cfg.disableReducedPerformanceMode =
            s.disable_reduced_performance_mode ?? cfg.disableReducedPerformanceMode
        cfg.hebrewWhisperModel = s.hebrew_model ?? cfg.hebrewWhisperModel
        cfg.hebrewWhisperModelRepo = s.hebrew_model_repo ?? cfg.hebrewWhisperModelRepo
        cfg.englishWhisperModel = s.english_model.map(AppConfig.canonicalWhisperModel) ?? cfg.englishWhisperModel
        cfg.englishWhisperModelRepo = s.english_model_repo ?? cfg.englishWhisperModelRepo
    }

    private static func applySummarization(_ s: SummarizationSection, to cfg: inout AppConfig) {
        cfg.llmBackend = s.backend ?? cfg.llmBackend
        cfg.llmModel = s.model ?? cfg.llmModel
        cfg.ollamaHost = s.ollama_host ?? cfg.ollamaHost
        cfg.promptOnStop = s.prompt_on_stop ?? cfg.promptOnStop
        cfg.outlineEnabled = s.outline ?? cfg.outlineEnabled
    }

    private static func applyPaths(_ s: PathsSection, to cfg: inout AppConfig) {
        cfg.sessionsDir = s.sessions_dir ?? cfg.sessionsDir
    }

    private static func applyAudio(_ s: AudioSection, to cfg: inout AppConfig) {
        cfg.audio.inputDeviceUID = s.input_device_uid ?? cfg.audio.inputDeviceUID
        cfg.audio.outputDeviceUID = s.output_device_uid ?? cfg.audio.outputDeviceUID
        cfg.audio.aec = s.aec ?? cfg.audio.aec
        cfg.audio.selfLabel = s.self_label ?? cfg.audio.selfLabel
        cfg.audio.otherLabel = s.other_label ?? cfg.audio.otherLabel
        cfg.audio.ffmpegPath = s.ffmpeg_path ?? cfg.audio.ffmpegPath
        cfg.audio.diarizeMicMultiuser = s.diarize_mic_multiuser ?? cfg.audio.diarizeMicMultiuser
    }

    private static func applyIntegrations(_ s: IntegrationsSection, to cfg: inout AppConfig) {
        cfg.integrations.obsidianEnabled = s.obsidian_enabled ?? cfg.integrations.obsidianEnabled
        cfg.integrations.obsidianVaultPath = s.obsidian_vault_path ?? cfg.integrations.obsidianVaultPath
        cfg.integrations.clipboardCopySummary =
            s.clipboard_copy_summary ?? cfg.integrations.clipboardCopySummary
        cfg.integrations.clipboardCopyTranscript =
            s.clipboard_copy_transcript ?? cfg.integrations.clipboardCopyTranscript
        cfg.integrations.exportFolderEnabled = s.export_folder_enabled ?? cfg.integrations.exportFolderEnabled
        cfg.integrations.exportFolderPath = s.export_folder_path ?? cfg.integrations.exportFolderPath
        if let formats = s.export_formats {
            cfg.integrations.exportFormats = formats
        }
        cfg.integrations.exportIncludeAudio = s.export_include_audio ?? cfg.integrations.exportIncludeAudio
        cfg.integrations.agentIndexEnabled = s.agent_index ?? cfg.integrations.agentIndexEnabled
    }

    private static func applyRetention(_ s: RetentionSection, to cfg: inout AppConfig) {
        cfg.retention.enabled = s.enabled ?? cfg.retention.enabled
        cfg.retention.days = max(1, s.days ?? cfg.retention.days)
        cfg.retention.deleteAudio = s.delete_audio ?? cfg.retention.deleteAudio
        cfg.retention.deleteTranscript = s.delete_transcript ?? cfg.retention.deleteTranscript
    }

    /// The `[retention]` lines of config.toml.
    private static func retentionTOML(_ cfg: AppConfig) -> String {
        """
        [retention]
        enabled = \(cfg.retention.enabled)
        days = \(cfg.retention.days)
        delete_audio = \(cfg.retention.deleteAudio)
        delete_transcript = \(cfg.retention.deleteTranscript)
        """
    }

    /// Path of the copy that `load` keeps when config.toml does not parse.
    static func backupPath(for path: URL) -> URL {
        path.appendingPathExtension("bak")
    }

    /// Copies the bytes of a config file that does not parse to `config.toml.bak`.
    /// The next `save` writes defaults over config.toml, so this is the only copy
    /// of the user's settings. Keep one backup: the newest file that did not parse.
    /// `save` only writes valid TOML, so the backup never holds defaults.
    private static func backUpUnreadable(_ data: Data, of path: URL) {
        let backup = backupPath(for: path)
        do {
            try data.write(to: backup, options: .atomic)
            logger.notice("saved unreadable config to \(backup.path, privacy: .public)")
        } catch {
            logger.error("config backup failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The `[summarization]` table.
    private static func summarizationTOML(_ cfg: AppConfig) -> String {
        """
        [summarization]
        backend = \(tomlString(cfg.llmBackend))
        model = \(tomlString(cfg.llmModel))
        ollama_host = \(tomlString(cfg.ollamaHost))
        prompt_on_stop = \(cfg.promptOnStop)
        outline = \(cfg.outlineEnabled)
        """
    }

    static func save(_ cfg: AppConfig, to path: URL = configPath) {
        let dir = path.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let autoRecordApps = tomlArray(cfg.meetingAutoRecordApps.sorted())
        let calendarNames = tomlArray(cfg.calendarNames)
        let exportFormats = tomlArray(cfg.integrations.exportFormats)
        let limits = cfg.concurrency.clamped
        let lines = """
        [pipeline]
        mode = \(tomlString(cfg.pipelineMode))
        meeting_auto_record = \(cfg.meetingAutoRecord)
        meeting_auto_record_delay = \(cfg.meetingAutoRecordDelay)
        meeting_auto_record_apps = [\(autoRecordApps)]
        max_meeting_participants = \(cfg.maxMeetingParticipants)
        zoom_enricher_enabled = \(cfg.zoomEnricherEnabled)
        calendar_enricher_enabled = \(cfg.calendarEnricherEnabled)
        calendar_names = [\(calendarNames)]
        scheduled_transcription_enabled = \(cfg.scheduledTranscriptionEnabled)
        scheduled_transcription_hour = \(cfg.scheduledTranscriptionHour)
        open_app_hotkey = \(tomlString(cfg.openAppHotkey))
        prompt_on_stop = \(cfg.promptOnStop)
        keep_screen_awake_while_recording = \(cfg.keepScreenAwakeWhileRecording)
        long_recording_threshold_minutes = \(cfg.longRecordingThresholdMinutes)
        api_transcriptions_at_once = \(limits.apiTranscriptions)
        api_summaries_at_once = \(limits.apiSummaries)
        subscription_transcriptions_at_once = \(limits.subscriptionTranscriptions)
        subscription_summaries_at_once = \(limits.subscriptionSummaries)

        [transcription]
        language = \(tomlString(cfg.language))
        backend = \(tomlString(cfg.transcriptionBackend))
        model = \(tomlString(cfg.whisperModel))
        model_repo = \(tomlString(cfg.whisperModelRepo))
        openai_model = \(tomlString(cfg.openaiTranscriptionModel))
        gemini_model = \(tomlString(cfg.geminiTranscriptionModel))
        gemini_subscription_model = \(tomlString(cfg.geminiSubscriptionModel))
        diarization = \(tomlString(cfg.diarization))
        num_speakers = \(cfg.numSpeakers)
        idle_unload_minutes = \(cfg.idleUnloadMinutes)
        disable_reduced_performance_mode = \(cfg.disableReducedPerformanceMode)
        hebrew_model = \(tomlString(cfg.hebrewWhisperModel))
        hebrew_model_repo = \(tomlString(cfg.hebrewWhisperModelRepo))
        english_model = \(tomlString(cfg.englishWhisperModel))
        english_model_repo = \(tomlString(cfg.englishWhisperModelRepo))

        \(summarizationTOML(cfg))

        [paths]
        sessions_dir = \(tomlString(cfg.sessionsDir))

        [audio]
        input_device_uid = \(tomlString(cfg.audio.inputDeviceUID))
        output_device_uid = \(tomlString(cfg.audio.outputDeviceUID))
        aec = \(cfg.audio.aec)
        self_label = \(tomlString(cfg.audio.selfLabel))
        other_label = \(tomlString(cfg.audio.otherLabel))
        ffmpeg_path = \(tomlString(cfg.audio.ffmpegPath))
        diarize_mic_multiuser = \(cfg.audio.diarizeMicMultiuser)

        [integrations]
        obsidian_enabled = \(cfg.integrations.obsidianEnabled)
        obsidian_vault_path = \(tomlString(cfg.integrations.obsidianVaultPath))
        clipboard_copy_summary = \(cfg.integrations.clipboardCopySummary)
        clipboard_copy_transcript = \(cfg.integrations.clipboardCopyTranscript)
        export_formats = [\(exportFormats)]
        export_folder_enabled = \(cfg.integrations.exportFolderEnabled)
        export_folder_path = \(tomlString(cfg.integrations.exportFolderPath))
        export_include_audio = \(cfg.integrations.exportIncludeAudio)
        agent_index = \(cfg.integrations.agentIndexEnabled)

        \(retentionTOML(cfg))

        \(usageTOML(cfg))
        """
        try? lines.write(to: path, atomically: true, encoding: .utf8)
    }

    /// The items of a TOML array of strings, without the brackets.
    static func tomlArray(_ values: [String]) -> String {
        values.map(tomlString).joined(separator: ", ")
    }

    /// Encode a string as a TOML basic string literal — wraps in quotes and
    /// escapes the characters TOML requires (`\`, `"`, and common control
    /// characters).  Without this, a user label containing a quote or a
    /// backslash would corrupt the file and prevent the next load.
    static func tomlString(_ s: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(s.count + 2)
        for ch in s {
            switch ch {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case "\u{08}": escaped += "\\b"
            case "\u{0C}": escaped += "\\f"
            default:
                // TOML basic strings forbid control chars (0x00–0x1F, 0x7F)
                // other than tab; encode via \uXXXX.
                let scalar = ch.unicodeScalars.first.map(\.value) ?? 0
                if scalar < 0x20 || scalar == 0x7F {
                    escaped += String(format: "\\u%04X", scalar)
                } else {
                    escaped.append(ch)
                }
            }
        }
        return "\"\(escaped)\""
    }
}
