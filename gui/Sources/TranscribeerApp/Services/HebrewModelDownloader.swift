import CryptoKit
import Darwin
import Foundation
import os
import TranscribeerCore
import ZstdExtractor

// MARK: - Error type

enum HebrewModelDownloadError: LocalizedError {
    case sha256Mismatch(expected: String, got: String)
    case extractionFailed(exitCode: Int32, stderr: String)
    case writeFailed(URL, underlying: Error)
    case network(underlying: Error)
    case missingBundles(archive: String)
    case downloadInProgress

    var errorDescription: String? {
        switch self {
        case .sha256Mismatch:
            "The download is damaged. Try again."
        case .extractionFailed:
            "Could not unpack the model. Make sure there is free disk space and try again."
        case let .writeFailed(url, underlying):
            "Could not save \(url.lastPathComponent): \(underlying.localizedDescription) "
                + "Make sure there is free disk space and try again."
        case let .network(underlying):
            "Could not download the model: \(underlying.localizedDescription) "
                + "Check your internet connection and try again."
        case .missingBundles:
            "The download does not contain a usable speech model. Try again later."
        case .downloadInProgress:
            "Another model download is in progress. Wait for it to finish and try again."
        }
    }
}

// MARK: - Progress throttle

/// Rate-limits progress callbacks so the main actor isn't flooded with updates.
/// Mirrors ProgressSink in TranscriptionService — minimum 1% delta.
private final class DownloadProgressSink: @unchecked Sendable {
    private let lock = NSLock()
    private var lastValue: Double = -1
    private static let threshold: Double = 0.01
    private let emit: @MainActor @Sendable (Double) -> Void

    init(emit: @escaping @MainActor @Sendable (Double) -> Void) {
        self.emit = emit
    }

    func submit(_ value: Double) {
        let shouldEmit = lock.withLock {
            let crossed = value == 1.0 || value == 0.0 || value - lastValue >= Self.threshold
            if crossed { lastValue = value }
            return crossed
        }
        guard shouldEmit else { return }
        let e = emit
        let v = value
        Task { @MainActor in e(v) }
    }
}

// MARK: - URLSession delegate

private final class DownloadDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progressSink: DownloadProgressSink
    private var observation: NSKeyValueObservation?
    init(progressSink: DownloadProgressSink) {
        self.progressSink = progressSink
    }

    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
        let sink = progressSink
        observation = task.progress.observe(\.fractionCompleted, options: [.initial, .new]) { progress, _ in
            guard progress.totalUnitCount > 0 else { return }
            sink.submit(progress.fractionCompleted)
        }
    }
}

// MARK: - Downloader

/// Downloads, verifies, and installs ivrit.ai CoreML models from GitHub Releases.
///
/// Cache layout:
///   `~/.transcribeer/models/models/argmaxinc/whisperkit-coreml/<extractedFolderName>/`
///
/// This path is identical to what `TranscriptionService.cachedModelFolder` scans so
/// WhisperKit picks up ivrit.ai models transparently — they sit alongside OpenAI variants
/// under the same `argmaxinc/whisperkit-coreml` prefix with no changes to TranscriptionService.
@Observable @MainActor
final class HebrewModelDownloader {
    /// App-wide instance so every surface (Settings, onboarding, History)
    /// observes the same in-flight download.
    static let shared = HebrewModelDownloader()

    // MARK: - Public state

    private(set) var progress: Double?
    private(set) var currentDownload: ModelManifestEntry?

    // MARK: - Private

    private let session: URLSession
    private let modelsBaseDir: URL
    private let logger = Logger(subsystem: "com.transcribeer", category: "model-downloader")

    /// Required CoreML bundles that must be present for a model to be considered installed.
    nonisolated private static let requiredBundles = [
        "AudioEncoder.mlmodelc",
        "TextDecoder.mlmodelc",
        "MelSpectrogram.mlmodelc",
    ]

    // MARK: - Init

    /// - Parameters:
    ///   - session: URLSession to use. Supply a custom session (with mock protocol) in tests.
    ///   - modelsBaseDir: Root for the WhisperKit cache layout. Defaults to
    ///     `~/.transcribeer/models/models/argmaxinc/whisperkit-coreml/`.
    init(session: URLSession = .shared, modelsBaseDir: URL? = nil) {
        self.session = session
        self.modelsBaseDir = modelsBaseDir ?? Self.defaultModelsBaseDir
    }

    nonisolated private static var defaultModelsBaseDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".transcribeer/models/models/argmaxinc/whisperkit-coreml", isDirectory: true)
    }

    // MARK: - Public API

    /// Returns true when the model's three required `.mlmodelc` bundles are present in the cache.
    nonisolated func isInstalled(_ entry: ModelManifestEntry) -> Bool {
        Self.hasRequiredBundles(modelsBaseDir.appendingPathComponent(entry.extractedFolderName, isDirectory: true))
    }

    nonisolated private static func hasRequiredBundles(_ folder: URL) -> Bool {
        let fm = FileManager.default
        return requiredBundles.allSatisfy { bundle in
            fm.fileExists(atPath: folder.appendingPathComponent(bundle).path)
        }
    }

    /// The published tarballs wrap the model in an extra folder of the same name,
    /// so search a few levels down for the directory that holds the bundles.
    nonisolated private static func findModelRoot(in dir: URL, depth: Int = 3) -> URL? {
        if hasRequiredBundles(dir) { return dir }
        guard depth > 0,
              let children = try? FileManager.default.contentsOfDirectory(
                  at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
              )
        else { return nil }
        for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if let root = findModelRoot(in: child, depth: depth - 1) { return root }
        }
        return nil
    }

    /// Earlier builds installed the tarball's wrapper folder as-is, leaving the
    /// model one level too deep. Flatten it in place instead of re-downloading.
    private func repairNestedInstall(_ entry: ModelManifestEntry) {
        let finalDest = modelsBaseDir.appendingPathComponent(entry.extractedFolderName, isDirectory: true)
        guard !isInstalled(entry), let root = Self.findModelRoot(in: finalDest), root != finalDest else { return }
        let fm = FileManager.default
        let staging = modelsBaseDir.appendingPathComponent(".\(entry.extractedFolderName)-\(UUID().uuidString)")
        do {
            try fm.moveItem(at: root, to: staging)
            try fm.removeItem(at: finalDest)
            try fm.moveItem(at: staging, to: finalDest)
            logger.info("Flattened nested install of \(entry.id, privacy: .public)")
        } catch {
            logger.error("Failed to flatten \(entry.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Download, verify, and install `entry`. No-op when already installed.
    ///
    /// - Throws: `HebrewModelDownloadError` on network failure, SHA mismatch, or extraction error.
    func download(_ entry: ModelManifestEntry) async throws {
        repairNestedInstall(entry)
        guard !isInstalled(entry) else {
            progress = 1.0
            return
        }

        let directoryLock = try lockDownloadDirectory()
        defer { try? directoryLock.close() }
        try removeAbandonedDownloads()
        currentDownload = entry
        progress = 0.0
        defer {
            currentDownload = nil
            progress = nil
        }

        let fm = FileManager.default
        let tmpDir = modelsBaseDir.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        let tarballDest = tmpDir.appendingPathComponent("\(entry.id).tar.zst")
        let extractDir = tmpDir.appendingPathComponent("extract", isDirectory: true)

        defer { try? fm.removeItem(at: tmpDir) }

        do {
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        } catch {
            throw HebrewModelDownloadError.writeFailed(tmpDir, underlying: error)
        }

        // Download
        let sink = DownloadProgressSink { [weak self] value in
            guard self?.currentDownload?.id == entry.id else { return }
            self?.progress = value
        }
        let downloadedURL = try await performDownload(
            url: entry.downloadURL,
            tarballDest: tarballDest,
            sink: sink
        )

        // SHA-256 verification
        if entry.sha256 == "__PENDING__" {
            logger.warning(
                "Skipping SHA-256 verification: sha256 is __PENDING__. Update ModelManifest.swift after upload."
            )
        } else {
            let digest = try computeSHA256(of: downloadedURL)
            guard digest == entry.sha256 else {
                try? fm.removeItem(at: downloadedURL)
                throw HebrewModelDownloadError.sha256Mismatch(expected: entry.sha256, got: digest)
            }
            logger.info("SHA-256 verified for \(entry.id, privacy: .public)")
        }

        // Extract tarball
        try await extract(tarball: downloadedURL, to: extractDir)

        // Atomic move into final cache location
        guard let extractedSource = Self.findModelRoot(in: extractDir) else {
            throw HebrewModelDownloadError.missingBundles(archive: entry.downloadURL.lastPathComponent)
        }
        let finalDest = modelsBaseDir.appendingPathComponent(entry.extractedFolderName, isDirectory: true)

        do {
            try fm.createDirectory(at: modelsBaseDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: finalDest.path) {
                try fm.removeItem(at: finalDest)
            }
            try fm.moveItem(at: extractedSource, to: finalDest)
        } catch {
            throw HebrewModelDownloadError.writeFailed(finalDest, underlying: error)
        }

        progress = 1.0
        logger.info("Installed \(entry.id, privacy: .public) at \(finalDest.path, privacy: .sensitive)")
    }

    // MARK: - Private helpers

    private func lockDownloadDirectory() throws -> FileHandle {
        let lockURL = modelsBaseDir.appendingPathComponent(".download.lock")
        do {
            try FileManager.default.createDirectory(at: modelsBaseDir, withIntermediateDirectories: true)
            let descriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                try? handle.close()
                if code == EWOULDBLOCK { throw HebrewModelDownloadError.downloadInProgress }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            // Keep the lock file in place; unlinking it would let another process take a separate lock.
            return handle
        } catch let error as HebrewModelDownloadError {
            throw error
        } catch {
            throw HebrewModelDownloadError.writeFailed(lockURL, underlying: error)
        }
    }

    private func removeAbandonedDownloads() throws {
        do {
            let folders = try FileManager.default.contentsOfDirectory(
                at: modelsBaseDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            for folder in folders where folder.lastPathComponent.hasPrefix(".download-") {
                let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                try FileManager.default.removeItem(at: folder)
            }
        } catch {
            throw HebrewModelDownloadError.writeFailed(modelsBaseDir, underlying: error)
        }
    }

    private func performDownload(
        url: URL,
        tarballDest: URL,
        sink: DownloadProgressSink
    ) async throws -> URL {
        let result: (URL, URLResponse)
        do {
            result = try await session.download(
                for: URLRequest(url: url),
                delegate: DownloadDelegate(progressSink: sink)
            )
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw HebrewModelDownloadError.network(underlying: error)
        }
        let downloadedURL = result.0
        defer { try? FileManager.default.removeItem(at: downloadedURL) }
        try Task.checkCancellation()
        do {
            try FileManager.default.moveItem(at: downloadedURL, to: tarballDest)
        } catch {
            throw HebrewModelDownloadError.writeFailed(tarballDest, underlying: error)
        }
        return tarballDest
    }

    /// Extracts a `.tar.zst` (or any libarchive-supported format) into `destination`
    /// using the system `libarchive.2.dylib` directly — no external `zstd` binary required.
    nonisolated private func extract(tarball: URL, to destination: URL) async throws {
        let bufLen: Int32 = 1024
        var errorBuf = [CChar](repeating: 0, count: Int(bufLen))
        let result = zstd_extract(tarball.path, destination.path, &errorBuf, bufLen)
        guard result == 0 else {
            let stderr = String(cString: errorBuf)
            throw HebrewModelDownloadError.extractionFailed(exitCode: result, stderr: stderr)
        }
    }

    nonisolated private func computeSHA256(of url: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw HebrewModelDownloadError.writeFailed(url, underlying: error)
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1024 * 1024 // 1 MB chunks
        while true {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
