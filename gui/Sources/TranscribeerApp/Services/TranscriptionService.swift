import CaptureCore
import Foundation
import TranscribeerCore
import WhisperKit

/// A single transcribed segment with timing info.
struct TranscriptSegment: Sendable {
    let start: Double // seconds
    let end: Double
    let text: String
    let speaker: String

    init(start: Double, end: Double, text: String, speaker: String = "") {
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }
}

/// Wraps WhisperKit for in-process speech-to-text transcription.
///
/// The heavy `kit.transcribe(...)` call is dispatched to a detached background
/// task so the main actor stays responsive — the UI can command-tab, scroll,
/// and repaint while a 55-minute meeting is being processed.
@Observable @MainActor
final class TranscriptionService {
    /// Current state of the loaded model.
    var modelState: ModelState = .unloaded

    /// The WhisperKit model currently being downloaded or loaded. `nil` when
    /// no `loadModel` call is in flight.
    var modelLoadActivity: ModelLoadActivity?

    struct ModelLoadActivity: Equatable {
        enum Phase: Equatable {
            /// Fraction is `nil` until the hub reports the total size.
            case downloading(fraction: Double?)
            /// Includes CoreML compiling the model for this Mac's Neural Engine,
            /// which can take minutes the first time a model is loaded.
            case loading
        }

        let modelName: String
        var phase: Phase
    }

    /// Set when the last attempt to download or install a model failed, so the
    /// History window can explain why transcription didn't start. Cleared on
    /// the next attempt or when the user dismisses it.
    var modelInstallFailure: ModelInstallFailure?

    struct ModelInstallFailure: Equatable {
        let modelName: String
        let message: String
    }

    /// Non-nil when the last `loadModel` call found insufficient RAM.
    /// Cleared when a new `loadModel` call begins.
    var ramWarning: RAMWarning?

    struct RAMWarning: Sendable {
        let available: Int64
        let required: Int64
    }

    var whisperKit: WhisperKit?
    var loadedModelName: String?
    var loadedModelRepo: String?

    /// Idle-unload timer. Cancelled at the start of every transcription and
    /// rearmed at the end of every successful transcription.
    var idleUnloadTimer: Task<Void, Never>?

    /// Transcriptions on this Mac that run now. A cloud job can end, and arm
    /// the idle timer, while a local job runs and uses the loaded model, so
    /// the timer does not unload while this is above zero.
    var localTranscriptions = 0

    /// Optional resource governor injected at app-root level. When nil,
    /// `TranscriptionBudget.standard` is used as a fallback.
    var resourceGovernor: ResourceGovernor?

    private static let modelsDir: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".transcribeer/models", isDirectory: true)
    }()

    /// macOS 14+ compute plan: encode + decode on the Neural Engine, mel on GPU.
    /// Keeps the CPU free for UI work. WhisperKit 1.x removed the prefill model,
    /// so there is no prefill compute unit to set.
    private static let aneComputeOptions = ModelComputeOptions(
        melCompute: .cpuAndGPU,
        audioEncoderCompute: .cpuAndNeuralEngine,
        textDecoderCompute: .cpuAndNeuralEngine
    )

    // MARK: - Model loading

    /// Load (and download if needed) a WhisperKit model.
    ///
    /// - Parameters:
    ///   - name: WhisperKit model identifier (e.g. `"openai_whisper-large-v3_turbo"`).
    ///     Legacy short names (e.g. `"large-v3-turbo"`) are migrated automatically.
    ///   - repo: Optional HuggingFace repo (`"owner/repo-name"`) to download from.
    ///     Pass `nil` to use the default `argmaxinc/whisperkit-coreml` repo.
    func loadModel(name: String = "openai_whisper-large-v3_turbo", repo: String? = nil) async throws {
        let modelRepo = repo.flatMap { $0.isEmpty ? nil : $0 }
        let alreadyLoaded = modelState == .loaded
            && loadedModelName == name
            && loadedModelRepo == modelRepo
        guard !alreadyLoaded else { return }

        let canonical = AppConfig.canonicalWhisperModel(name)

        // RAM pre-flight: warn when available memory is less than 1.5× the model's
        // expected footprint. Loading continues regardless — the warning surfaces in
        // the UI so the user can switch models if they want to.
        ramWarning = nil
        if let expected = ModelCatalogService.expectedRAMBytes(for: canonical) {
            let available = Self.availablePhysicalMemory()
            let threshold = Int64(Double(expected) * 1.5)
            if available > 0, available < threshold {
                ramWarning = RAMWarning(available: available, required: expected)
            }
        }

        let modelFolder = try await ensureModelOnDisk(canonical, repo: modelRepo)
        modelState = .loading
        modelLoadActivity = ModelLoadActivity(modelName: canonical, phase: .loading)
        defer { modelLoadActivity = nil }

        do {
            let config = WhisperKitConfig(
                model: canonical,
                downloadBase: Self.modelsDir,
                modelRepo: modelRepo,
                modelFolder: modelFolder.path,
                computeOptions: Self.aneComputeOptions,
                verbose: false,
                logLevel: .none,
                prewarm: true,
                load: true,
                download: false
            )

            let kit = try await WhisperKit(config)
            kit.modelStateCallback = { @Sendable [weak self] (_: ModelState?, newState: ModelState) in
                Task { @MainActor in
                    self?.modelState = newState
                }
            }

            whisperKit = kit
            modelState = kit.modelState
            loadedModelName = name
            loadedModelRepo = modelRepo
        } catch {
            modelState = .unloaded
            throw error
        }
    }

    /// Makes sure `canonical` is in the local model cache, downloading it when
    /// missing. Download progress is published through `modelLoadActivity`.
    ///
    /// ivrit.ai models aren't in argmaxinc/whisperkit-coreml; they ship as
    /// tarballs installed by `HebrewModelDownloader` into the same cache layout.
    func ensureModelOnDisk(_ canonical: String, repo modelRepo: String?) async throws -> URL {
        modelInstallFailure = nil
        do {
            return try await fetchModelIfNeeded(canonical, repo: modelRepo)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            modelInstallFailure = ModelInstallFailure(modelName: canonical, message: error.localizedDescription)
            throw error
        }
    }

    private func fetchModelIfNeeded(_ canonical: String, repo modelRepo: String?) async throws -> URL {
        let downloadBase = Self.modelsDir
        if let cached = WhisperModelCache.folder(variant: canonical, repo: modelRepo, downloadBase: downloadBase) {
            return cached
        }
        try FileManager.default.createDirectory(at: downloadBase, withIntermediateDirectories: true)

        if modelRepo == nil, let entry = ModelManifest.all.first(where: { $0.id == canonical }) {
            try await HebrewModelDownloader.shared.download(entry)
            let folder = WhisperModelCache.folder(variant: canonical, repo: nil, downloadBase: downloadBase)
            guard let folder else {
                throw TranscriptionError.modelNotFound(
                    model: canonical,
                    repo: entry.downloadURL.absoluteString,
                    detail: "installed archive is missing CoreML bundles"
                )
            }
            return folder
        }

        let repo = modelRepo ?? WhisperModelCache.defaultRepo
        modelState = .downloading
        modelLoadActivity = ModelLoadActivity(modelName: canonical, phase: .downloading(fraction: nil))
        do {
            let folder = try await WhisperKit.download(
                variant: canonical,
                downloadBase: downloadBase,
                from: repo,
                progressCallback: { [weak self] progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in self?.applyDownloadProgress(fraction) }
                }
            )
            return folder
        } catch {
            modelState = .unloaded
            modelLoadActivity = nil
            if case WhisperError.modelsUnavailable(let detail) = error {
                throw TranscriptionError.modelNotFound(model: canonical, repo: repo, detail: detail)
            }
            throw error
        }
    }

    /// Hub progress fires per chunk; only publish whole-percent changes so the
    /// banner doesn't re-render hundreds of times per second.
    private func applyDownloadProgress(_ fraction: Double) {
        guard case .downloading(let current) = modelLoadActivity?.phase else { return }
        let rounded = (fraction * 100).rounded(.down) / 100
        guard current != rounded else { return }
        modelLoadActivity?.phase = .downloading(fraction: rounded)
    }

    /// Transcribe a session directory. Progress, live segments and the
    /// detected language go to `run`, which belongs to one job.
    ///
    /// Picks the backend from `config.transcriptionBackend`:
    /// - `whisperkit` runs locally via `DualSourceTranscriber` (current path).
    /// - `tinyasr` runs locally via `TinyASRTranscriber`.
    /// - `speech_analyzer` runs Apple's on-device SpeechAnalyzer.
    /// - `openai` / `gemini` call the cloud API per audio source and merge
    ///   segments using the same timing/labelling rules.
    ///
    /// Every backend labels speakers with `DualSourceTranscriber.labelAndMerge`,
    /// always with the voices on the microphone not separated: the pipeline
    /// saves the transcript first and separates them as a second step
    /// (`PipelineRunner.separateSpeakers`), so a transcript never waits in
    /// memory for the end of a recording.
    ///
    /// Cancel the calling task to stop it: every backend stops on cancellation.
    ///
    /// - Returns: The transcript text and its `segments.json` content.
    func transcribe(session: URL, config: AppConfig, run: TranscriptionRun) async throws -> TranscriptResult {
        var config = config
        config.audio.diarizeMicMultiuser = false
        let timing = try readTiming(from: session)
        let backend = TranscriptionBackend.from(config.transcriptionBackend)
        if backend.isLocal {
            localTranscriptions += 1
        }
        defer {
            if backend.isLocal { localTranscriptions -= 1 }
        }
        switch backend {
        case .whisperkit:
            return try await transcribeLocal(session: session, config: config, timing: timing, run: run)
        case .tinyasr:
            return try await transcribeTinyASR(session: session, config: config, timing: timing, run: run)
        case .speechAnalyzer:
            return try await transcribeSpeechAnalyzer(session: session, config: config, timing: timing, run: run)
        case .openai, .gemini, .geminiSubscription:
            return try await transcribeCloud(
                session: session,
                config: config,
                timing: timing,
                backend: backend,
                run: run,
            )
        }
    }

    // MARK: - Local (WhisperKit)

    private func transcribeLocal(
        session: URL,
        config: AppConfig,
        timing: DualSourceTranscriber.TimingInfo,
        run: TranscriptionRun,
    ) async throws -> TranscriptResult {
        disarmIdleTimer()
        run.detectedLanguage = nil

        let originalLanguage = config.language
        let config = await routeAutoLanguage(session: session, config: config)
        let effective = effectiveModel(for: config)
        let canonical = AppConfig.canonicalWhisperModel(effective.name)

        // Download up front so progress is visible; ChunkedTranscriber then loads
        // the model from the cache instead of asking the hub for it.
        _ = try await ensureModelOnDisk(canonical, repo: effective.repo)
        modelLoadActivity = ModelLoadActivity(modelName: canonical, phase: .loading)
        defer { modelLoadActivity = nil }

        let coreCfg = Self.coreConfig(from: config, model: canonical, repo: effective.repo)

        run.begin()
        let onMicProgress: @Sendable (Double) -> Void = { value in
            Task { @MainActor in self.applyMicProgress(value, to: run) }
        }
        let onSysProgress: @Sendable (Double) -> Void = { value in
            Task { @MainActor in self.applySysProgress(value, to: run) }
        }
        let budget = resourceGovernor?.currentBudget() ?? .standard
        let task = Task.detached(priority: .userInitiated) {
            () -> DualSourceTranscriber.TranscriptionOutput in
            try Task.checkCancellation()
            return try await DualSourceTranscriber.transcribe(
                session: session,
                cfg: coreCfg,
                timing: timing,
                budget: budget,
                onMicProgress: onMicProgress,
                onSysProgress: onSysProgress,
                onSeparationStage: { stage in Task { @MainActor in run.speakerStage = stage } }
            )
        }
        defer { run.end() }

        let output = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }

        // Persist detected language when the run was in auto mode (routing
        // pins `config.language` to what it detected).
        if Self.routedLanguages.contains(config.language), config.language != originalLanguage {
            run.detectedLanguage = config.language
        } else if config.language == "auto", let detected = output.detectedLanguage, !detected.isEmpty {
            run.detectedLanguage = detected
        }

        run.liveSegments = output.segments.map(Self.toLiveSegment)
        return TranscriptResult(output.segments)
    }

    /// Unload the current model and free memory.
    func unloadModel() async {
        disarmIdleTimer()
        if let kit = whisperKit {
            whisperKit = nil
            await kit.unloadModels()
        }
        modelState = .unloaded
        loadedModelName = nil
        loadedModelRepo = nil
    }
}

// MARK: - Segment mapping + progress helpers

@MainActor
extension TranscriptionService {
    /// Maps the app config to the config that `DualSourceTranscriber` reads.
    static func coreConfig(from config: AppConfig, model: String, repo: String?) -> TranscribeerCore.AppConfig {
        var coreCfg = TranscribeerCore.AppConfig()
        coreCfg.language = config.language
        coreCfg.whisperModel = model
        coreCfg.whisperModelRepo = repo ?? ""
        coreCfg.diarization = config.diarization
        coreCfg.numSpeakers = config.numSpeakers
        coreCfg.audio.selfLabel = config.audio.selfLabel
        coreCfg.audio.otherLabel = config.audio.otherLabel
        coreCfg.audio.diarizeMicMultiuser = config.audio.diarizeMicMultiuser
        return coreCfg
    }

    /// Speaker labelling rules every backend shares (`DualSourceTranscriber.labelAndMerge`).
    nonisolated static func speakerOptions(from config: AppConfig) -> DualSourceTranscriber.SpeakerOptions {
        .init(
            selfLabel: config.audio.selfLabel,
            otherLabel: config.audio.otherLabel,
            diarizeMic: config.audio.diarizeMicMultiuser,
            numSpeakers: config.numSpeakers > 0 ? config.numSpeakers : nil
        )
    }

    static func toLiveSegment(_ seg: LabeledSegment) -> TranscriptSegment {
        TranscriptSegment(start: seg.start, end: seg.end, text: seg.text, speaker: seg.speaker)
    }

    func applyMicProgress(_ value: Double, to run: TranscriptionRun) {
        run.applyMicProgress(value)
        clearLoadingActivity(after: run)
    }

    func applySysProgress(_ value: Double, to run: TranscriptionRun) {
        run.applySysProgress(value)
        clearLoadingActivity(after: run)
    }

    /// The first transcribed chunk means the model finished loading.
    private func clearLoadingActivity(after run: TranscriptionRun) {
        if let progress = run.progress, progress > 0, case .loading = modelLoadActivity?.phase {
            modelLoadActivity = nil
        }
    }
}

// MARK: - Idle unload timer

@MainActor
extension TranscriptionService {
    /// Arm an idle-unload countdown. Any previous timer is cancelled first.
    /// Passing `minutes == 0` disables the feature for this call.
    func armIdleTimer(minutes: Int) {
        idleUnloadTimer?.cancel()
        idleUnloadTimer = nil
        guard minutes > 0 else { return }
        idleUnloadTimer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(minutes * 60))
            } catch {
                return // cancelled
            }
            guard !Task.isCancelled else { return }
            Task { @MainActor [weak self] in
                await self?.idleTimerFired(minutes: minutes)
            }
        }
    }

    /// Unloads the model, unless a local transcription runs: then the
    /// countdown starts again, so the model is not taken away from that run
    /// and is still unloaded after it.
    func idleTimerFired(minutes: Int) async {
        guard localTranscriptions == 0 else {
            armIdleTimer(minutes: minutes)
            return
        }
        await unloadModel()
    }

    /// Cancel the pending idle-unload timer.
    func disarmIdleTimer() {
        idleUnloadTimer?.cancel()
        idleUnloadTimer = nil
    }
}

// MARK: - System memory helpers

extension TranscriptionService {
    /// Returns the number of bytes available for new allocations as reported by
    /// the kernel's VM statistics. Returns 0 when the query fails (the caller
    /// treats 0 as "unknown" and skips the pre-flight warning).
    static func availablePhysicalMemory() -> Int64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pageSize = Int64(vm_kernel_page_size)
        return (Int64(stats.free_count) + Int64(stats.inactive_count)) * pageSize
    }
}

/// Rate-limits progress callbacks so the main actor isn't flooded with updates.
///
/// Sendable because WhisperKit's KVO callback crosses thread boundaries. We
/// use an `NSLock` rather than an actor to keep the submit call synchronous.
final class ProgressSink: @unchecked Sendable {
    private let lock = NSLock()
    private var lastValue: Double = -1
    private let emit: @Sendable (Double) -> Void

    /// Minimum delta before a new value is forwarded (1 percentage point).
    private static let threshold: Double = 0.01

    init(emit: @escaping @Sendable (Double) -> Void) {
        self.emit = emit
    }

    func submit(_ value: Double) {
        let shouldEmit = lock.withLock {
            let crossedThreshold = value == 1.0 || value == 0 || value - lastValue >= Self.threshold
            if crossedThreshold { lastValue = value }
            return crossedThreshold
        }
        if shouldEmit { emit(value) }
    }
}

enum TranscriptionError: LocalizedError {
    case modelNotLoaded
    /// WhisperKit could not find a matching CoreML folder for `model` inside `repo`.
    case modelNotFound(model: String, repo: String, detail: String)
    case missingAPIKey(backend: String, envVar: String)
    /// `retryAfter` carries the parsed `Retry-After` header (seconds), if any,
    /// so `CloudRetryPolicy` can honour server-requested backoff.
    case httpError(backend: String, status: Int, body: String, retryAfter: TimeInterval? = nil)
    case invalidResponse(backend: String, detail: String)
    case network(backend: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "The speech model did not load. Try again. If it fails again, "
                + "pick another model in Settings → Transcription."
        case let .modelNotFound(model, repo, _):
            return "Model not found. Please check the model or repo name and try again. "
                + "WhisperKit looked for a folder named \"\(model)\" inside \"\(repo)\". "
                + "Make sure the repo exists, is in CoreML format (.mlmodelc bundles), "
                + "and that the \"Model folder in repo\" field matches a folder inside it. "
                + "CTranslate2 / faster-whisper repos (e.g. ending in -ct2) are not "
                + "supported — convert to CoreML first with scripts/convert-ivrit-ai.sh."
        case let .missingAPIKey(backend, envVar):
            let envHint = envVar.isEmpty ? "" : " or set $\(envVar)"
            return "\(backend) API key missing — add it in Settings → Transcription\(envHint)."
        case let .httpError(backend, status, body, _):
            return "\(backend) transcription failed (HTTP \(status)): \(body)"
        case let .invalidResponse(backend, detail):
            return "\(backend) returned an unexpected response: \(detail)"
        case let .network(backend, detail):
            return "\(backend) network error: \(detail)"
        }
    }
}
