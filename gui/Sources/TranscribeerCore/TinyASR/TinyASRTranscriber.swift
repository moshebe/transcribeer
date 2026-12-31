import Foundation
import os

/// tinyasr backend: transcribes a session folder with the tinyasr library.
///
/// Reads the same per-source audio (mic + sys) as the WhisperKit path and
/// merges with `DualSourceTranscriber.mergeAndTag`, so the transcript format,
/// timing and speaker labels are the same for every backend.
///
/// tinyasr transcribes one language per recognition. With `auto`, `tinylid`
/// detects the language of each source before recognition.
public enum TinyASRTranscriber {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "TinyASRTranscriber")

    /// Audio given to language detection. `tinylid` uses the first 30 s of
    /// speech; a recording often starts with silence, so read more than that.
    static let detectionWindowSeconds = 180.0

    public struct Options: Sendable {
        /// `auto` or a language code (`en`, `he`).
        public var language: String
        public var selfLabel: String
        public var otherLabel: String
        public var context: TinyASRContext

        public init(
            language: String,
            selfLabel: String,
            otherLabel: String,
            context: TinyASRContext = .init()
        ) {
            self.language = language
            self.selfLabel = selfLabel
            self.otherLabel = otherLabel
            self.context = context
        }
    }

    /// Progress callbacks. All are called from a background thread.
    public struct Progress: Sendable {
        /// Fraction 0…1 of a model download. Called only when a file is missing.
        public var onDownload: (@Sendable (Double) -> Void)?
        public var onMic: (@Sendable (Double) -> Void)?
        public var onSys: (@Sendable (Double) -> Void)?

        public init(
            onDownload: (@Sendable (Double) -> Void)? = nil,
            onMic: (@Sendable (Double) -> Void)? = nil,
            onSys: (@Sendable (Double) -> Void)? = nil
        ) {
            self.onDownload = onDownload
            self.onMic = onMic
            self.onSys = onSys
        }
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
                language: languages[mixedURL] ?? fallbackLanguage,
                run: run,
                onProgress: progress.onMic
            )
            // Same label as the WhisperKit path gives a mixed file without diarization.
            let labeled = result.map { segment in
                LabeledSegment(start: segment.start, end: segment.end, speaker: "Speaker", text: segment.text)
            }
            return .init(segments: labeled, detectedLanguage: languages[mixedURL])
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
                language: languages[url] ?? fallbackLanguage,
                run: run,
                onProgress: url == micURL ? progress.onMic : progress.onSys
            )
        }

        let mic = micURL.flatMap { segments[$0] }
        let sys = sysURL.flatMap { segments[$0] }
        if (mic?.isEmpty ?? true) && (sys?.isEmpty ?? true) {
            throw AudioValidationError.silent(url: micURL ?? sysURL ?? session, probeSeconds: 0)
        }

        let merged = DualSourceTranscriber.mergeAndTag(
            micSegments: mic,
            sysSegments: sys,
            timing: timing,
            selfLabel: options.selfLabel,
            otherLabel: options.otherLabel
        )
        let detected = micURL.flatMap { languages[$0] } ?? sysURL.flatMap { languages[$0] }
        return .init(segments: merged, detectedLanguage: detected)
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
    ) async throws -> [URL: String] {
        let store = run.store
        let requested = run.options.language.lowercased()
        guard requested == "auto" || requested.isEmpty else {
            guard TinyASRModelCatalog.model(forLanguage: requested) != nil else {
                throw TinyASRError.unsupportedLanguage(run.options.language)
            }
            return Dictionary(uniqueKeysWithValues: urls.map { ($0, TinyASRModelCatalog.baseCode(requested)) })
        }

        try await store.ensureInstalled(
            [TinyASRModelCatalog.vad, TinyASRModelCatalog.languageID],
            onProgress: run.progress.onDownload
        )
        let detector = try TinyASRLanguageDetector(
            modelURL: store.url(for: TinyASRModelCatalog.languageID),
            vadURL: store.url(for: TinyASRModelCatalog.vad)
        )

        var detected: [URL: String] = [:]
        for url in urls {
            try Task.checkCancellation()
            let reader = try TinyASRAudioReader(url: url)
            guard let samples = try reader.read(seconds: detectionWindowSeconds) else { continue }
            let candidates = TinyASRModelCatalog.autoDetectLanguages
            if let result = detector.detect(samples: samples, candidates: candidates) {
                detected[url] = TinyASRModelCatalog.baseCode(result.language)
                logger.info(
                    """
                    detected \(result.language, privacy: .public) p=\(result.probability, privacy: .public) \
                    in \(url.lastPathComponent, privacy: .public)
                    """
                )
            }
        }

        let common = urls.lazy.compactMap { detected[$0] }.first ?? fallbackLanguage
        return Dictionary(uniqueKeysWithValues: urls.map { ($0, detected[$0] ?? common) })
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
        try await store.ensureInstalled([TinyASRModelCatalog.vad, model.file], onProgress: run.progress.onDownload)

        let engine = try TinyASREngine(
            modelURL: store.url(for: model.file),
            vadURL: store.url(for: TinyASRModelCatalog.vad)
        )
        let reader = try TinyASRAudioReader(url: url)
        let words = try engine.transcribe(
            reader: reader,
            language: language,
            context: run.options.context,
            onProgress: onProgress
        )
        return TinyASRSegmenter.segments(from: words)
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
