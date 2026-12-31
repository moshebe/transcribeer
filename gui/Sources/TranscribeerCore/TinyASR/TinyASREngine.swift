import Foundation
import TinyASR

/// A loaded tinyasr recognizer (one model file plus the VAD file).
///
/// The C library is not thread-safe per object. Use one engine from one task
/// at a time; `TinyASRTranscriber` runs its audio sources in sequence.
final class TinyASREngine {
    /// Language codes the model file names, e.g. `["en", "es", "it", "pt"]`.
    let languages: [String]

    private let models: OpaquePointer

    init(modelURL: URL, vadURL: URL) throws {
        var error = [CChar](repeating: 0, count: 512)
        guard let loaded = tinyasr_load_file(modelURL.path, vadURL.path, &error, error.count) else {
            throw TinyASRError.modelLoadFailed(String(cString: error))
        }
        models = loaded
        languages = (0..<tinyasr_lang_count(loaded)).compactMap { index in
            tinyasr_lang(loaded, index).map { String(cString: $0) }
        }
        tinyasr_set_threads(loaded, Self.threadCount)
    }

    deinit {
        tinyasr_free(models)
    }

    /// The performance cores, at most 4: tinyasr gets no faster with more,
    /// and mixing in efficiency cores makes each step wait for the slowest.
    private static let threadCount: UInt32 = {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let found = sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0
        return UInt32(min(max(found ? cores : 2, 1), 4))
    }()

    /// The model's own code for an app language code, or `nil` when the model
    /// does not have the language. `he-IL` and `he` both match `he`; `uz`
    /// matches the model's first variant (`uz-Latn`).
    func modelLanguage(for code: String) -> String? {
        let wanted = code.lowercased()
        let base = TinyASRModelCatalog.baseCode(code)
        if let exact = languages.first(where: { $0.lowercased() == wanted }) { return exact }
        if let plain = languages.first(where: { $0.lowercased() == base }) { return plain }
        return languages.first { $0.lowercased().hasPrefix(base + "-") }
    }

    /// Transcribe a whole file with the full-context pass.
    ///
    /// - Parameters:
    ///   - language: exactly one language code; tinyasr never guesses.
    ///   - context: names and terms to bias recognition toward (title, description).
    ///   - onProgress: decoded fraction 0…1 of the file.
    func transcribe(
        reader: TinyASRAudioReader,
        language: String,
        context: TinyASRContext,
        onProgress: (@Sendable (Double) -> Void)?
    ) throws -> [TinyASRWord] {
        guard let modelLanguage = modelLanguage(for: language) else {
            throw TinyASRError.unsupportedLanguage(language)
        }
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models, modelLanguage, 0, &error, error.count) else {
            throw TinyASRError.recognitionFailed(String(cString: error))
        }
        defer { tinyasr_file_free(file) }

        if !context.isEmpty {
            tinyasr_file_set_context(file, context.title, context.description, nil, 0)
        }

        var words: [TinyASRWord] = []
        let decoder = JSONDecoder()
        func drain() throws {
            while let json = tinyasr_file_next(file) {
                let data = Data(bytes: json, count: strlen(json))
                do {
                    words += try decoder.decode([TinyASRWord].self, from: data)
                } catch {
                    throw TinyASRError.recognitionFailed("unexpected output from the recognizer")
                }
            }
            if reader.duration > 0 {
                let position = Double(tinyasr_file_position(file))
                onProgress?(min(1, max(0, position / reader.duration)))
            }
        }

        onProgress?(0)
        while let samples = try reader.read(seconds: 10) {
            try Task.checkCancellation()
            samples.withUnsafeBufferPointer { tinyasr_file_push(file, $0.baseAddress, $0.count) }
            try drain()
        }
        tinyasr_file_finish(file)
        try drain()
        onProgress?(1)
        return words
    }
}

/// Text that biases recognition toward the names and terms of one meeting.
public struct TinyASRContext: Sendable, Equatable {
    public var title: String?
    public var description: String?

    public init(title: String? = nil, description: String? = nil) {
        self.title = title
        self.description = description
    }

    var isEmpty: Bool {
        (title ?? "").isEmpty && (description ?? "").isEmpty
    }
}

/// Spoken language detection (`tinylid`). Hears only the speech in the audio.
final class TinyASRLanguageDetector {
    private let model: OpaquePointer

    init(modelURL: URL, vadURL: URL) throws {
        let modelData: Data
        let vadData: Data
        do {
            modelData = try Data(contentsOf: modelURL)
            vadData = try Data(contentsOf: vadURL)
        } catch {
            throw TinyASRError.modelLoadFailed(error.localizedDescription)
        }
        let loaded = modelData.withUnsafeBytes { bytes in
            tinylid_load(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard let loaded else {
            throw TinyASRError.modelLoadFailed("the language detection file is not valid")
        }
        let vadStatus = vadData.withUnsafeBytes { bytes in
            tinylid_set_vad(loaded, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard vadStatus == 0 else {
            tinylid_free(loaded)
            throw TinyASRError.modelLoadFailed("the voice detection file is not valid")
        }
        model = loaded
    }

    deinit {
        tinylid_free(model)
    }

    /// Which of `candidates` is spoken in 16 kHz mono `samples`.
    /// Returns `nil` when the audio has no speech.
    func detect(samples: [Float], candidates: [String]) -> (language: String, probability: Float)? {
        var language = [CChar](repeating: 0, count: 32)
        var probability: Float = 0
        let status = samples.withUnsafeBufferPointer { audio in
            tinylid_detect(
                model,
                audio.baseAddress,
                audio.count,
                candidates.joined(separator: ","),
                &language,
                language.count,
                &probability
            )
        }
        guard status == 1 else { return nil }
        return (String(cString: language), probability)
    }
}
