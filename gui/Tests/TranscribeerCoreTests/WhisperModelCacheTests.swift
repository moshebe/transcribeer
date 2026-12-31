import Foundation
import Testing
@testable import TranscribeerCore

/// Builds model folders on disk in the layout WhisperKit downloads them.
struct WhisperModelCacheTests {
    private static let milWithWeights = #"tensor<fp16, [1]> w = const()[val = tensor<fp16, [1]>"#
        + #"(BLOBFILE(path = string("@model_path/weights/weight.bin"), offset = uint64(64)))];"#

    private let base: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("model-cache-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    private func variantFolder(_ variant: String, repo: String = WhisperModelCache.defaultRepo) -> URL {
        base.appendingPathComponent("models/\(repo)/\(variant)", isDirectory: true)
    }

    /// Writes one `.mlmodelc` bundle. `weights: false` leaves out
    /// `weights/weight.bin`, as a download that stopped part way does.
    private func writeBundle(
        _ name: String,
        in folder: URL,
        mil: String? = milWithWeights,
        weights: Bool = true
    ) throws {
        let bundle = folder.appendingPathComponent(name, isDirectory: true)
        let weightsDir = bundle.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weightsDir, withIntermediateDirectories: true)
        try Data([0]).write(to: bundle.appendingPathComponent("coremldata.bin"))
        if let mil {
            try Data(mil.utf8).write(to: bundle.appendingPathComponent("model.mil"))
        }
        if weights {
            try Data([0]).write(to: weightsDir.appendingPathComponent("weight.bin"))
        }
    }

    private func writeModel(_ variant: String, repo: String = WhisperModelCache.defaultRepo) throws -> URL {
        let folder = variantFolder(variant, repo: repo)
        for name in ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"] {
            try writeBundle(name, in: folder)
        }
        // WhisperKit downloads the prefill model too.
        try writeBundle("TextDecoderContextPrefill.mlmodelc", in: folder)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("config.json"))
        return folder
    }

    @Test("A complete downloaded model is found without a new download")
    func oldCompleteModelIsCached() throws {
        let folder = try writeModel("openai_whisper-large-v3_turbo")
        let found = WhisperModelCache.folder(variant: "openai_whisper-large-v3_turbo", repo: nil, downloadBase: base)
        #expect(found?.standardizedFileURL == folder.standardizedFileURL)
    }

    @Test("A model in a custom repo is found under that repo")
    func customRepo() throws {
        let folder = try writeModel("ivrit-ai_whisper-large-v3-turbo", repo: "owner/custom-coreml")
        let found = WhisperModelCache.folder(
            variant: "ivrit-ai_whisper-large-v3-turbo",
            repo: "owner/custom-coreml",
            downloadBase: base
        )
        #expect(found?.standardizedFileURL == folder.standardizedFileURL)
    }

    @Test("A bundle without the weights its model.mil refers to is not cached")
    func missingWeightsIsNotCached() throws {
        let folder = try writeModel("openai_whisper-large-v3_turbo")
        let weights = folder.appendingPathComponent("TextDecoder.mlmodelc/weights/weight.bin")
        try FileManager.default.removeItem(at: weights)
        let found = WhisperModelCache.folder(variant: "openai_whisper-large-v3_turbo", repo: nil, downloadBase: base)
        #expect(found == nil)
    }

    @Test("A bundle whose program has no weight file is complete")
    func programWithoutWeights() throws {
        let bundle = variantFolder("tiny")
        try writeBundle("MelSpectrogram.mlmodelc", in: bundle, mil: "program(1.0) {}", weights: false)
        #expect(WhisperModelCache.isComplete(bundle: bundle.appendingPathComponent("MelSpectrogram.mlmodelc")))
    }

    @Test("A missing bundle is not cached")
    func missingBundle() throws {
        let folder = try writeModel("openai_whisper-tiny")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("AudioEncoder.mlmodelc"))
        #expect(WhisperModelCache.folder(variant: "openai_whisper-tiny", repo: nil, downloadBase: base) == nil)
    }

    @Test("isComplete(folder:) matches the folder lookup")
    func folderCompleteness() throws {
        let folder = try writeModel("openai_whisper-base")
        #expect(WhisperModelCache.isComplete(folder: folder))
        let weights = folder.appendingPathComponent("AudioEncoder.mlmodelc/weights/weight.bin")
        try FileManager.default.removeItem(at: weights)
        #expect(!WhisperModelCache.isComplete(folder: folder))
        // A folder with only some bundle names, as a stopped download leaves it, is not complete.
        let partial = variantFolder("partial")
        try FileManager.default.createDirectory(
            at: partial.appendingPathComponent("AudioEncoder.mlmodelc"),
            withIntermediateDirectories: true,
        )
        #expect(!WhisperModelCache.isComplete(folder: partial))
    }

    @Test("A repo without an owner is rejected")
    func malformedRepo() {
        #expect(WhisperModelCache.folder(variant: "openai_whisper-tiny", repo: "no-owner", downloadBase: base) == nil)
    }
}
