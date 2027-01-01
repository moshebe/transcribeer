import Foundation
import os

/// tinyasr backend: transcribes a session folder with the tinyasr library.
///
/// Reads the same per-source audio (mic + sys) as the WhisperKit path and
/// merges with `DualSourceTranscriber.labelAndMerge`, so the transcript format,
/// timing and speaker labels are the same for every backend.
///
/// tinyasr transcribes one language per recognition. With `auto`, `tinylid`
/// detects the language of each source before recognition.
public enum TinyASRTranscriber {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "TinyASRTranscriber")

    /// Audio given to language detection in one step. `tinylid` uses the first
    /// 30 s of speech; a recording often starts with silence, so read more than that.
    static let detectionWindowSeconds = 180.0

    /// Steps to read before detection stops: 30 minutes of audio with no speech.
    static let detectionMaxWindows = 10

    public struct Options: Sendable {
        /// `auto` or a language code (`en`, `he`).
        public var language: String
        public var speakers: DualSourceTranscriber.SpeakerOptions
        public var context: TinyASRContext

        public init(
            language: String,
            speakers: DualSourceTranscriber.SpeakerOptions,
            context: TinyASRContext = .init()
        ) {
            self.language = language
            self.speakers = speakers
            self.context = context
        }
    }

    /// Progress callbacks. All are called from a background thread.
    public struct Progress: Sendable {
        /// Fraction 0…1 of a model download. Called only when a file is missing.
        public var onDownload: (@Sendable (Double) -> Void)?
        public var onMic: (@Sendable (Double) -> Void)?
        public var onSys: (@Sendable (Double) -> Void)?
        /// Told when mic speaker separation waits or runs (`DiarizationGate.Stage`).
        public var onSeparationStage: (@Sendable (DiarizationGate.Stage) -> Void)?

        public init(
            onDownload: (@Sendable (Double) -> Void)? = nil,
            onMic: (@Sendable (Double) -> Void)? = nil,
            onSys: (@Sendable (Double) -> Void)? = nil,
            onSeparationStage: (@Sendable (DiarizationGate.Stage) -> Void)? = nil
        ) {
            self.onDownload = onDownload
            self.onMic = onMic
            self.onSys = onSys
            self.onSeparationStage = onSeparationStage
        }
    }

    /// The language of each file, and what `auto` really detected.
    private struct Languages {
        var byFile: [URL: String]
        /// `nil` when `auto` found no speech and used `fallbackLanguage`.
        var detected: String?
    }

    /// What every step of one `transcribe` call needs.
    private struct Run {
        let options: Options
        let store: TinyASRModelStore
        let progress: Progress
    }

    /// Transcribe a session directory.
    public static func transcribe(
        session: URL,
        options: Options,
        timing: DualSourceTranscriber.TimingInfo,
        store: TinyASRModelStore = .init(),
        progress: Progress = .init()
    ) async throws -> DualSourceTranscriber.TranscriptionOutput {
        let run = Run(options: options, store: store, progress: progress)
        let micURL = SourceAudioFiles.preferredURL(in: session, source: .mic)
        let sysURL = SourceAudioFiles.preferredURL(in: session, source: .sys)

        guard micURL != nil || sysURL != nil else {
            // Legacy session with one mixed file.
            let mixedURL = session.appendingPathComponent("audio.m4a")
            let languages = try await resolveLanguages(for: [mixedURL], run: run)
            let result = try await transcribeFile(
                mixedURL,
                language: languages.byFile[mixedURL] ?? fallbackLanguage,
                run: run,
                onProgress: progress.onMic
            )
            // Same label as the WhisperKit path gives a mixed file without diarization.
            let labeled = result.map { segment in
                LabeledSegment(
                    start: segment.start,
                    end: segment.end,
                    speaker: "Speaker",
                    text: segment.text,
                    source: .mixed
                )
            }
            return .init(segments: labeled, detectedLanguage: languages.detected)
        }

        let audible = [micURL, sysURL].compactMap(\.self).filter(isAudible)
        guard !audible.isEmpty else {
            throw AudioValidationError.silent(url: micURL ?? sysURL ?? session, probeSeconds: 0)
        }
        let languages = try await resolveLanguages(for: audible, run: run)

        // In sequence: one recognition already uses all performance cores.
        var segments: [URL: [TranscriptSegment]] = [:]
        for url in audible {
            segments[url] = try await transcribeFile(
                url,
                language: languages.byFile[url] ?? fallbackLanguage,
                run: run,
                onProgress: url == micURL ? progress.onMic : progress.onSys
            )
        }

        let mic = micURL.flatMap { segments[$0] }
        let sys = sysURL.flatMap { segments[$0] }
        if (mic?.isEmpty ?? true) && (sys?.isEmpty ?? true) {
            throw AudioValidationError.silent(url: micURL ?? sysURL ?? session, probeSeconds: 0)
        }

        let merged = try await DualSourceTranscriber.labelAndMerge(
            micSegments: mic,
            sysSegments: sys,
            micURL: micURL,
            timing: timing,
            options: options.speakers,
            onSeparationStage: progress.onSeparationStage
        )
        return .init(segments: merged, detectedLanguage: languages.detected)
    }

    // MARK: - Language

    /// Used when `auto` finds no speech to detect a language from.
    static let fallbackLanguage = "en"

    /// The language to transcribe each file in.
    ///
    /// An explicit language applies to every file. With `auto`, each file is
    /// detected by itself; a file with no detectable speech takes the language
    /// of the other file.
    private static func resolveLanguages(
        for urls: [URL],
        run: Run
    ) async throws -> Languages {
        let store = run.store
        let requested = run.options.language.lowercased()
        guard requested == "auto" || requested.isEmpty else {
            guard TinyASRModelCatalog.model(forLanguage: requested) != nil else {
                throw TinyASRError.unsupportedLanguage(run.options.language)
            }
            let code = TinyASRModelCatalog.baseCode(requested)
            return Languages(byFile: Dictionary(uniqueKeysWithValues: urls.map { ($0, code) }), detected: code)
        }

        let files = [TinyASRModelCatalog.vad, TinyASRModelCatalog.languageID]
        try await store.ensureInstalled(files, onProgress: run.progress.onDownload)
        let detector = try removingOnLoadFailure(files, from: store) {
            try TinyASRLanguageDetector(
                modelURL: store.url(for: TinyASRModelCatalog.languageID),
                vadURL: store.url(for: TinyASRModelCatalog.vad)
            )
        }

        var detected: [URL: String] = [:]
        for url in urls {
            detected[url] = try detectLanguage(of: url, with: detector)
        }

        let first = urls.lazy.compactMap { detected[$0] }.first
        if first == nil {
            logger.info("no speech found for language detection; using \(fallbackLanguage, privacy: .public)")
        }
        let common = first ?? fallbackLanguage
        return Languages(
            byFile: Dictionary(uniqueKeysWithValues: urls.map { ($0, detected[$0] ?? common) }),
            detected: first
        )
    }

    /// Reads the file one window at a time until a window has speech.
    private static func detectLanguage(of url: URL, with detector: TinyASRLanguageDetector) throws -> String? {
        let reader = try TinyASRAudioReader(url: url)
        for _ in 0..<detectionMaxWindows {
            try Task.checkCancellation()
            guard let samples = try reader.read(seconds: detectionWindowSeconds) else { return nil }
            let candidates = TinyASRModelCatalog.autoDetectLanguages
            guard let result = detector.detect(samples: samples, candidates: candidates) else { continue }
            logger.info(
                """
                detected \(result.language, privacy: .public) p=\(result.probability, privacy: .public) \
                in \(url.lastPathComponent, privacy: .public)
                """
            )
            return TinyASRModelCatalog.baseCode(result.language)
        }
        return nil
    }

    /// A file that does not load is damaged. Remove it, so that the next run
    /// downloads it again; the user cannot repair it another way.
    private static func removingOnLoadFailure<T>(
        _ files: [TinyASRModelFile],
        from store: TinyASRModelStore,
        _ load: () throws -> T
    ) throws -> T {
        do {
            return try load()
        } catch let error as TinyASRError {
            if case .modelLoadFailed = error {
                try? store.remove(files)
            }
            throw error
        }
    }

    // MARK: - One file

    private static func transcribeFile(
        _ url: URL,
        language: String,
        run: Run,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> [TranscriptSegment] {
        let store = run.store
        try Task.checkCancellation()
        guard let model = TinyASRModelCatalog.model(forLanguage: language) else {
            throw TinyASRError.unsupportedLanguage(language)
        }
        let files = [TinyASRModelCatalog.vad, model.file]
        try await store.ensureInstalled(files, onProgress: run.progress.onDownload)

        // The recognition is one long synchronous C call. Run it off the
        // shared task pool, at the priority of work the user waits for.
        let context = run.options.context
        let recognition = Task.detached(priority: .userInitiated) {
            let engine = try removingOnLoadFailure(files, from: store) {
                try TinyASREngine(
                    modelURL: store.url(for: model.file),
                    vadURL: store.url(for: TinyASRModelCatalog.vad)
                )
            }
            let reader = try TinyASRAudioReader(url: url)
            let words = try engine.transcribe(
                reader: reader,
                language: language,
                context: context,
                onProgress: onProgress
            )
            return TinyASRSegmenter.segments(from: words)
        }
        return try await withTaskCancellationHandler {
            try await recognition.value
        } onCancel: {
            recognition.cancel()
        }
    }

    private static func isAudible(_ url: URL) -> Bool {
        do {
            try AudioValidation.ensureAudibleSignal(at: url)
            return true
        } catch {
            logger.info(
                """
                source \(url.lastPathComponent, privacy: .public) silent, skipping: \
                \(error.localizedDescription, privacy: .public)
                """
            )
            return false
        }
    }
}
