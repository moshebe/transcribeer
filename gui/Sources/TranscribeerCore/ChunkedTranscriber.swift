import Foundation
import WhisperKit

/// Transcribes a long audio file by splitting it into chunks processed in parallel.
public enum ChunkedTranscriber {
    /// Audio duration (seconds) above which chunked parallel transcription is used.
    public static let chunkingThreshold: Double = 600 // 10 minutes

    /// Result of a chunked transcription: the merged segments plus the language
    /// WhisperKit detected when `language == "auto"`. `detectedLanguage` is `nil`
    /// when an explicit language code was requested.
    public struct TranscriptionOutput: Sendable {
        public let segments: [TranscriptSegment]
        /// Two-letter ISO 639-1 code (e.g. `"he"`, `"en"`) detected by Whisper.
        /// `nil` when the caller supplied an explicit language rather than `"auto"`.
        public let detectedLanguage: String?

        public init(segments: [TranscriptSegment], detectedLanguage: String?) {
            self.segments = segments
            self.detectedLanguage = detectedLanguage
        }
    }

    /// Transcribe `audioURL` using N parallel WhisperKit instances.
    ///
    /// - Parameters:
    ///   - audioURL: The full WAV file to transcribe.
    ///   - modelName: WhisperKit model name (e.g. `"openai_whisper-large-v3_turbo"`).
    ///   - modelRepo: Optional HuggingFace repo for a custom model (pass nil to use default).
    ///   - downloadBase: Directory where models are cached.
    ///   - language: Language code or `"auto"`.
    ///   - chunkDuration: Duration of each chunk in seconds (default 600).
    ///   - maxConcurrency: Maximum parallel WhisperKit instances (default 2).
    ///   - onProgress: Called with fraction (0–1) as chunks complete.
    public static func transcribe(
        audioURL: URL,
        modelName: String,
        modelRepo: String?,
        downloadBase: URL,
        language: String,
        chunkDuration: Double = 600,
        budget: TranscriptionBudget = .standard,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> TranscriptionOutput {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-chunks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let chunks = try AudioChunker.split(
            source: audioURL,
            chunkDuration: chunkDuration,
            tempDir: tempDir
        )
        guard !chunks.isEmpty else {
            return TranscriptionOutput(segments: [], detectedLanguage: nil)
        }

        let kitConfig = makeKitConfig(modelName: modelName, modelRepo: modelRepo, downloadBase: downloadBase)

        if !budget.allowParallel {
            return try await transcribeSequential(
                chunks: chunks,
                kitConfig: kitConfig,
                language: language,
                onProgress: onProgress
            )
        }

        // Load N WhisperKit instances in parallel
        let n = min(chunks.count, budget.maxConcurrency)
        var kits: [WhisperKit] = []
        try await withThrowingTaskGroup(of: LoadedKit.self) { group in
            for _ in 0..<n {
                group.addTask { try await loadKit(kitConfig) }
            }
            for try await loaded in group {
                kits.append(loaded.kit)
            }
        }

        let totalChunks = chunks.count
        var completedChunks = 0
        var chunkResults: [(offset: Double, segments: [TranscriptSegment])] = []
        // Capture the language WhisperKit reported for the first non-empty chunk.
        // Only meaningful when `language == "auto"`; ignored otherwise.
        var firstDetectedLanguage: String?

        // Batches of N — each kit handles exactly one chunk per batch
        let batches = stride(from: 0, to: chunks.count, by: n).map { start in
            Array(chunks[start..<min(start + n, chunks.count)])
        }

        for batch in batches {
            var batchResults: [(idx: Int, offset: Double, output: ChunkOutput)] = []

            try await withThrowingTaskGroup(
                of: (Int, Double, ChunkOutput).self
            ) { group in
                for (batchIdx, chunk) in batch.enumerated() {
                    let kit = kits[batchIdx]
                    let offset = chunk.startOffset
                    group.addTask {
                        let out = try await Self.transcribeChunk(
                            url: chunk.url,
                            kit: kit,
                            language: language
                        )
                        return (batchIdx, offset, out)
                    }
                }
                for try await (idx, offset, out) in group {
                    batchResults.append((idx, offset, out))
                }
            }

            batchResults.sort { $0.idx < $1.idx }
            for r in batchResults {
                chunkResults.append((offset: r.offset, segments: r.output.segments))
                if firstDetectedLanguage == nil, let lang = r.output.detectedLanguage {
                    firstDetectedLanguage = lang
                }
            }
            completedChunks += batch.count
            onProgress?(Double(completedChunks) / Double(totalChunks))
        }

        let segments = mergeChunkResults(chunkResults)
        let detected = language == "auto" ? firstDetectedLanguage : nil
        return TranscriptionOutput(segments: segments, detectedLanguage: detected)
    }

    /// Whisper decoding options for meeting audio.
    ///
    /// The quality thresholds are the reference Whisper values. They are set
    /// here on purpose, so a WhisperKit upgrade cannot change them quietly:
    /// - `compressionRatioThreshold` 2.4: text that gzip shrinks more than
    ///   2.4x is a loop, so the window is decoded again at a higher temperature.
    /// - `logProbThreshold` -1.0 and `firstTokenLogProbThreshold` -1.5: low
    ///   confidence also triggers a new decode. WhisperKit 1.2 changed the
    ///   default of `firstTokenLogProbThreshold` to `nil`; this keeps -1.5.
    /// - `noSpeechThreshold` 0.6: the reference value. Since WhisperKit 1.2 the
    ///   no-speech probability is computed, so a window that is likely silent
    ///   and has low confidence is not decoded again, and text the model
    ///   invents over silence can be dropped. `HallucinationFilter` still runs
    ///   after it and also measures silence in the audio.
    /// - `maxInitialTimestamp` 1.0: the first timestamp of a window may not be
    ///   later than 1 s. This is the reference value and the WhisperKit 1.2
    ///   default (0.18 had no limit).
    /// - `temperatureFallbackCount` 5: up to five new decodes (0.2 to 1.0).
    ///   WhisperKit keeps the last try even when it still loops, so
    ///   `HallucinationFilter` runs after it.
    /// - `skipSpecialTokens`: keeps `<|0.00|>`-style tokens out of the text.
    /// - `suppressBlank` stays off, as before the 1.x upgrade. WhisperKit 0.18
    ///   never applied it; 1.x does, so turning it on is a separate change that
    ///   needs its own e2e measurement.
    /// - `.vad` chunking: cut windows at pauses. Silent windows are still decoded.
    public static func decodingOptions(language: String) -> DecodingOptions {
        let lang: String? = language == "auto" ? nil : language
        // With the default prefill prompt, WhisperKit only detects the language
        // when asked to. Otherwise a nil language falls back to English.
        return DecodingOptions(
            verbose: false,
            language: lang,
            temperature: 0,
            temperatureIncrementOnFallback: 0.2,
            temperatureFallbackCount: 5,
            detectLanguage: lang == nil,
            skipSpecialTokens: true,
            maxInitialTimestamp: 1.0,
            suppressBlank: false,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0,
            firstTokenLogProbThreshold: -1.5,
            noSpeechThreshold: 0.6,
            chunkingStrategy: .vad
        )
    }

    /// Merge per-chunk results into a single sorted segment array.
    /// Public for unit testing without WhisperKit.
    public static func mergeChunkResults(
        _ chunkResults: [(offset: Double, segments: [TranscriptSegment])]
    ) -> [TranscriptSegment] {
        chunkResults
            .flatMap { chunk in
                chunk.segments.compactMap { seg in
                    let text = seg.text.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { return nil }
                    return TranscriptSegment(
                        start: seg.start + chunk.offset,
                        end: seg.end + chunk.offset,
                        text: text,
                        compressionRatio: seg.compressionRatio
                    )
                }
            }
            .sorted { $0.start < $1.start }
    }

    // MARK: - Private

    /// Sequential path: one WhisperKit instance, processes chunks one at a time.
    /// Used when `budget.allowParallel == false` (e.g. memory pressure critical).
    private static func transcribeSequential(
        chunks: [AudioChunker.Chunk],
        kitConfig: WhisperKitConfig,
        language: String,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> TranscriptionOutput {
        let kit = try await loadKit(kitConfig).kit
        var chunkResults: [(offset: Double, segments: [TranscriptSegment])] = []
        var firstDetectedLanguage: String?
        let total = chunks.count

        for (idx, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let out = try await transcribeChunk(url: chunk.url, kit: kit, language: language)
            chunkResults.append((offset: chunk.startOffset, segments: out.segments))
            if firstDetectedLanguage == nil { firstDetectedLanguage = out.detectedLanguage }
            onProgress?(Double(idx + 1) / Double(total))
        }

        let segments = mergeChunkResults(chunkResults)
        let detected = language == "auto" ? firstDetectedLanguage : nil
        return TranscriptionOutput(segments: segments, detectedLanguage: detected)
    }

    /// Hands a freshly loaded `WhisperKit` out of its loading task.
    ///
    /// `WhisperKit` is not `Sendable` yet (planned upstream). It is safe here:
    /// the loading task drops its reference, and afterwards exactly one task
    /// at a time uses each instance (one chunk per kit per batch).
    private struct LoadedKit: @unchecked Sendable {
        let kit: WhisperKit
    }

    /// Intermediate result per chunk, carrying language alongside segments.
    private struct ChunkOutput: Sendable {
        let segments: [TranscriptSegment]
        /// Language code WhisperKit assigned to this chunk.
        /// Non-nil only when the caller requested auto-detection and a result was returned.
        let detectedLanguage: String?
    }

    /// Load straight from the cache when possible. A hub lookup would fail for
    /// models that aren't published in the repo (e.g. locally installed ivrit.ai).
    private static func makeKitConfig(modelName: String, modelRepo: String?, downloadBase: URL) -> WhisperKitConfig {
        let cachedFolder = WhisperModelCache.folder(variant: modelName, repo: modelRepo, downloadBase: downloadBase)
        return WhisperKitConfig(
            model: modelName,
            downloadBase: downloadBase,
            modelRepo: modelRepo,
            modelFolder: cachedFolder?.path,
            verbose: false,
            logLevel: .none,
            prewarm: true,
            load: true,
            download: cachedFolder == nil
        )
    }

    /// Load through `FirstLoadGate` so a cold tokenizer cache is filled by one
    /// instance before the others start (see the gate's docs for the race).
    /// Returns the instance in `LoadedKit`: the gate needs a `Sendable` result.
    private static func loadKit(_ config: WhisperKitConfig) async throws -> LoadedKit {
        let key = [config.modelRepo ?? "", config.model ?? ""].joined(separator: "/")
        // `WhisperKitConfig` is not `Sendable`. WhisperKit's init does not change it.
        nonisolated(unsafe) let config = config
        return try await FirstLoadGate.shared.run(key: key) { LoadedKit(kit: try await WhisperKit(config)) }
    }

    private static func transcribeChunk(
        url: URL,
        kit: WhisperKit,
        language: String
    ) async throws -> ChunkOutput {
        let options = decodingOptions(language: language)
        let results: [TranscriptionResult] = try await kit.transcribe(
            audioPath: url.path,
            decodeOptions: options
        )
        let segments = results.flatMap { result in
            result.segments.map { seg in
                TranscriptSegment(
                    start: Double(seg.start),
                    end: Double(seg.end),
                    text: seg.text,
                    compressionRatio: Double(seg.compressionRatio)
                )
            }
        }
        // Capture the language detected for the first non-empty result when in auto mode.
        let detected = language == "auto"
            ? results.first(where: { !$0.language.isEmpty })?.language
            : nil
        return ChunkOutput(segments: segments, detectedLanguage: detected)
    }
}
