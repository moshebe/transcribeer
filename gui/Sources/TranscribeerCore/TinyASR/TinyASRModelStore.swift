import CryptoKit
import Foundation
import os
import zlib

/// Downloads tinyasr model files from Hugging Face and keeps them on disk.
///
/// Layout: `<baseDir>/<revision prefix>/<file>` (decompressed). A new pinned
/// revision gets a new folder; folders of other revisions are removed after
/// the first successful install, so files of two library versions never mix.
public struct TinyASRModelStore: Sendable {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "TinyASRModelStore")

    /// `~/.transcribeer/models/tinyasr`.
    public static let defaultBaseDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".transcribeer/models/tinyasr", isDirectory: true)

    public let baseDir: URL
    private let session: URLSession

    public init(baseDir: URL = Self.defaultBaseDir, session: URLSession = .shared) {
        self.baseDir = baseDir
        self.session = session
    }

    var revisionDir: URL {
        baseDir.appendingPathComponent(String(TinyASRModelCatalog.revision.prefix(12)), isDirectory: true)
    }

    public func url(for file: TinyASRModelFile) -> URL {
        revisionDir.appendingPathComponent(file.name)
    }

    public func isInstalled(_ file: TinyASRModelFile) -> Bool {
        FileManager.default.fileExists(atPath: url(for: file).path)
    }

    /// A recognizer is usable when its own file and the VAD file are on disk.
    public func isInstalled(_ model: TinyASRModel) -> Bool {
        isInstalled(model.file) && isInstalled(TinyASRModelCatalog.vad)
    }

    /// Delete a recognizer file. The shared VAD and language files go with the
    /// last recognizer, so Delete in Settings also clears a damaged shared file.
    public func remove(_ model: TinyASRModel) throws {
        try remove([model.file])
        let anyLeft = TinyASRModelCatalog.models.contains { isInstalled($0.file) }
        if !anyLeft {
            try remove([TinyASRModelCatalog.vad, TinyASRModelCatalog.languageID])
        }
    }

    /// Delete files, so that the next `ensureInstalled` downloads them again.
    public func remove(_ files: [TinyASRModelFile]) throws {
        for file in files {
            let target = url(for: file)
            guard FileManager.default.fileExists(atPath: target.path) else { continue }
            try FileManager.default.removeItem(at: target)
        }
    }

    /// Download every file in `files` that is not on disk.
    ///
    /// - Parameter onProgress: fraction 0…1 over the bytes still to download.
    ///   Not called when nothing has to be downloaded.
    public func ensureInstalled(
        _ files: [TinyASRModelFile],
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let missing = files.filter { !isInstalled($0) }
        guard !missing.isEmpty else { return }
        removeStaleStaging()

        let total = Double(missing.reduce(0) { $0 + $1.sizeBytes })
        var done = 0.0
        onProgress?(0)
        for file in missing {
            try Task.checkCancellation()
            let base = done
            let size = Double(file.sizeBytes)
            try await install(file) { fraction in
                onProgress?(min(1, (base + fraction * size) / total))
            }
            done += size
        }
        onProgress?(1)
        removeOtherRevisions()
    }

    // MARK: - Install one file

    private func install(_ file: TinyASRModelFile, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let fileManager = FileManager.default
        let staging = revisionDir.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }

        let downloaded: URL
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let (tempURL, response) = try await session.download(
                for: URLRequest(url: file.downloadURL),
                delegate: ProgressDelegate(onProgress: onProgress)
            )
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? fileManager.removeItem(at: tempURL)
                throw TinyASRError.downloadFailed(file: file.name, detail: "HTTP \(http.statusCode)")
            }
            downloaded = staging.appendingPathComponent("\(file.name).gz")
            try fileManager.moveItem(at: tempURL, to: downloaded)
        } catch let error as TinyASRError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw TinyASRError.downloadFailed(file: file.name, detail: error.localizedDescription)
        }

        guard try Self.sha256(of: downloaded) == file.sha256 else {
            throw TinyASRError.checksumMismatch(file: file.name)
        }

        let unpacked = staging.appendingPathComponent(file.name)
        do {
            try Self.gunzip(downloaded, to: unpacked)
            try fileManager.moveItem(at: unpacked, to: url(for: file))
        } catch let error as TinyASRError {
            throw error
        } catch {
            // Another download of the same file finished first. Its file passed
            // the same checksum, so use it.
            guard isInstalled(file) else {
                throw TinyASRError.installFailed(file: file.name, detail: error.localizedDescription)
            }
        }
        Self.logger.info("installed \(file.name, privacy: .public)")
    }

    /// A staging folder older than this is from a download that a crash or a
    /// quit interrupted. A newer one can belong to a download in progress.
    static let stagingMaxAge: TimeInterval = 3600

    private func removeStaleStaging() {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: revisionDir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let limit = Date().addingTimeInterval(-Self.stagingMaxAge)
        for child in children where child.lastPathComponent.hasPrefix(".staging-") {
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            guard let modified, modified < limit else { continue }
            try? fileManager.removeItem(at: child)
        }
    }

    private func removeOtherRevisions() {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: baseDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let current = revisionDir.lastPathComponent
        for child in children where child.lastPathComponent != current {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            try? fileManager.removeItem(at: child)
        }
    }

    // MARK: - File helpers

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Decompress a `.gz` file with the system zlib, 1 MB at a time.
    static func gunzip(_ source: URL, to destination: URL) throws {
        let name = source.lastPathComponent
        guard let input = gzopen(source.path, "rb") else {
            throw TinyASRError.installFailed(file: name, detail: "cannot open the archive")
        }
        defer { gzclose(input) }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw TinyASRError.installFailed(file: name, detail: "cannot create the output file")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = buffer.withUnsafeMutableBytes { gzread(input, $0.baseAddress, UInt32($0.count)) }
            if count < 0 {
                throw TinyASRError.installFailed(file: name, detail: "the archive is damaged")
            }
            if count == 0 { break }
            try output.write(contentsOf: Data(buffer[0..<Int(count)]))
        }
    }
}

// MARK: - Download progress

/// Reports the download task's progress. The async `URLSession.download`
/// does not call the `didWriteData` delegate method, so observe the task.
private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
        let report = onProgress
        observation = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            guard progress.totalUnitCount > 0 else { return }
            report(progress.fractionCompleted)
        }
    }
}
