import Foundation

/// Locates WhisperKit model folders already on disk, using the layout `HubApi`
/// produces under `downloadBase` (`models/<owner>/<repo>/<variant>`).
///
/// WhisperKit 0.18 and 1.x use the same layout, so a model downloaded before
/// the 1.x upgrade loads without a new download. 1.x no longer uses
/// `TextDecoderContextPrefill.mlmodelc`; an old folder may still hold it, and
/// WhisperKit ignores it.
public enum WhisperModelCache {
    public static let defaultRepo = "argmaxinc/whisperkit-coreml"

    /// Minimum viable set of CoreML bundles WhisperKit needs to load.
    private static let requiredBundles = [
        "AudioEncoder.mlmodelc",
        "TextDecoder.mlmodelc",
        "MelSpectrogram.mlmodelc",
    ]

    /// Weight file that a compiled ML Program refers to from its `model.mil`.
    private static let weightFile = "weights/weight.bin"

    public static func folder(variant: String, repo: String?, downloadBase: URL) -> URL? {
        let parts = (repo ?? defaultRepo).split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }

        let folder = downloadBase
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(String(parts[0]), isDirectory: true)
            .appendingPathComponent(String(parts[1]), isDirectory: true)
            .appendingPathComponent(variant, isDirectory: true)

        let allComplete = requiredBundles.allSatisfy { name in
            isComplete(bundle: folder.appendingPathComponent(name, isDirectory: true))
        }
        return allComplete ? folder : nil
    }

    /// A bundle is complete when it exists and has the weight file its
    /// `model.mil` refers to.
    ///
    /// A download that stopped part way can leave a bundle without
    /// `weights/weight.bin` (WhisperKit 0.18 returned such a folder when a
    /// download was cancelled). WhisperKit cannot load it, so it must not
    /// count as cached: the caller then downloads the model again, and the
    /// hub fetches only the files that are missing.
    static func isComplete(bundle: URL) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: bundle.path) else { return false }
        if fileManager.fileExists(atPath: bundle.appendingPathComponent(weightFile).path) { return true }
        // Read `model.mil` only on this rare path: it can be several MB.
        let mil = bundle.appendingPathComponent("model.mil")
        guard let program = try? String(contentsOf: mil, encoding: .utf8) else { return true }
        return !program.contains("@model_path/\(weightFile)")
    }
}
