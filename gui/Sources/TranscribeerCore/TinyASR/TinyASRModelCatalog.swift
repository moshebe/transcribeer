import Foundation

/// One file of the tinyasr model set on Hugging Face (`TelegramMessenger/TinyASR`).
///
/// Files are published gzip-compressed. `sha256` and `sizeBytes` describe the
/// `.gz` file as downloaded; the store keeps the decompressed file.
public struct TinyASRModelFile: Sendable, Equatable {
    /// File name on disk after decompression, e.g. `he.tzf`.
    public let name: String
    public let sizeBytes: Int64
    public let sha256: String

    public var downloadURL: URL {
        TinyASRModelCatalog.repoBase.appendingPathComponent("\(name).gz")
    }
}

/// A recognizer model and the languages it can transcribe.
public struct TinyASRModel: Sendable, Equatable, Identifiable {
    public let file: TinyASRModelFile
    public let displayName: String
    /// Language codes in the app's form (`en`, `he`). One recognition uses one of them.
    public let languages: [String]

    public var id: String { file.name }
}

/// Compile-time list of the tinyasr files the app uses.
///
/// The revision, sizes and digests are pinned. They belong to the library
/// commit in `scripts/build-tinyasr.sh`: a model file made for another library
/// version does not load. Change both together.
public enum TinyASRModelCatalog {
    /// Hugging Face revision (commit) of `TelegramMessenger/TinyASR`.
    public static let revision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"

    static let repoBase: URL = {
        let raw = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(revision)/models"
        guard let url = URL(string: raw) else {
            // Compile-time constant: this path is unreachable in practice.
            preconditionFailure("Invalid tinyasr model URL")
        }
        return url
    }()

    /// Silero voice activity detection. The recognizer and the language
    /// detector both need it.
    public static let vad = TinyASRModelFile(
        name: "silero_vad.onnx",
        sizeBytes: 1_936_861,
        sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"
    )

    /// Spoken language detection (`tinylid`). Used when the language is `auto`.
    public static let languageID = TinyASRModelFile(
        name: "tinylid.bin",
        sizeBytes: 3_877_996,
        sha256: "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"
    )

    public static let hebrew = TinyASRModel(
        file: TinyASRModelFile(
            name: "he.tzf",
            sizeBytes: 37_799_563,
            sha256: "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365"
        ),
        displayName: "Hebrew",
        languages: ["he"]
    )

    public static let english = TinyASRModel(
        file: TinyASRModelFile(
            name: "en-es-it-pt.tzf",
            sizeBytes: 32_201_841,
            sha256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20"
        ),
        displayName: "English, Spanish, Italian, Portuguese",
        languages: ["en", "es", "it", "pt"]
    )

    /// Order matters: the first model that lists a language is used for it.
    public static let models: [TinyASRModel] = [hebrew, english]

    public static func model(forLanguage code: String) -> TinyASRModel? {
        let wanted = baseCode(code)
        return models.first { $0.languages.contains(wanted) }
    }

    /// Languages the app offers for automatic detection with this backend.
    public static let autoDetectLanguages = ["en", "he"]

    /// `he-IL` → `he`. tinyasr matches language codes without a region.
    static func baseCode(_ code: String) -> String {
        let lowered = code.lowercased()
        return lowered.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? lowered
    }
}
