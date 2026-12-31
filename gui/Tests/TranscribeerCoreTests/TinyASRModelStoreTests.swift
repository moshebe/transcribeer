import CryptoKit
import Foundation
import Testing
import zlib
@testable import TranscribeerCore

/// Serves canned bodies for the store's downloads. No network.
private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bodies: [String: Data] = [:]

    static func setBody(_ data: Data?, forFile name: String) {
        lock.withLock { bodies[name] = data }
    }

    override static func canInit(with _: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.lock.withLock { Self.bodies[url.lastPathComponent] }
        let status = body == nil ? 404 : 200
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct TinyASRModelStoreTests {
    private let baseDir: URL
    private let store: TinyASRModelStore

    init() throws {
        baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tinyasr-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        store = TinyASRModelStore(baseDir: baseDir, session: URLSession(configuration: configuration))
    }

    private func gzip(_ data: Data) throws -> Data {
        let url = baseDir.appendingPathComponent("fixture-\(UUID().uuidString).gz")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try #require(gzopen(url.path, "wb"))
        let written = data.withUnsafeBytes { gzwrite(file, $0.baseAddress, UInt32($0.count)) }
        gzclose(file)
        #expect(Int(written) == data.count)
        return try Data(contentsOf: url)
    }

    private func modelFile(name: String, archive: Data) -> TinyASRModelFile {
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        return TinyASRModelFile(name: name, sizeBytes: Int64(archive.count), sha256: digest)
    }

    @Test("Installs a file: downloads, checks the digest, decompresses")
    func installs() async throws {
        let content = Data((0..<200_000).map { UInt8($0 % 251) })
        let archive = try gzip(content)
        let file = modelFile(name: "ok.tzf", archive: archive)
        StubURLProtocol.setBody(archive, forFile: "ok.tzf.gz")

        #expect(store.isInstalled(file) == false)
        try await store.ensureInstalled([file])

        #expect(store.isInstalled(file))
        #expect(try Data(contentsOf: store.url(for: file)) == content)
        // No staging folder stays behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.revisionDir.path)
        #expect(leftovers == ["ok.tzf"])
    }

    @Test("A file with a wrong digest is not installed")
    func rejectsWrongDigest() async throws {
        let archive = try gzip(Data("model".utf8))
        let file = TinyASRModelFile(name: "bad.tzf", sizeBytes: Int64(archive.count), sha256: "00")
        StubURLProtocol.setBody(archive, forFile: "bad.tzf.gz")

        await #expect(throws: TinyASRError.checksumMismatch(file: "bad.tzf")) {
            try await store.ensureInstalled([file])
        }
        #expect(store.isInstalled(file) == false)
    }

    @Test("An HTTP error is a download failure")
    func reportsHTTPError() async throws {
        let file = TinyASRModelFile(name: "missing.tzf", sizeBytes: 1, sha256: "00")
        StubURLProtocol.setBody(nil, forFile: "missing.tzf.gz")

        await #expect(throws: TinyASRError.downloadFailed(file: "missing.tzf", detail: "HTTP 404")) {
            try await store.ensureInstalled([file])
        }
    }

    @Test("A file on disk is not downloaded again")
    func skipsInstalledFiles() async throws {
        let file = TinyASRModelFile(name: "cached.tzf", sizeBytes: 1, sha256: "00")
        try FileManager.default.createDirectory(at: store.revisionDir, withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: store.url(for: file))
        // The stub has no body for it: a download would throw.
        StubURLProtocol.setBody(nil, forFile: "cached.tzf.gz")

        try await store.ensureInstalled([file])

        #expect(try Data(contentsOf: store.url(for: file)) == Data("cached".utf8))
    }

    @Test("Folders of other revisions are removed after an install")
    func removesOtherRevisions() async throws {
        let old = baseDir.appendingPathComponent("0123456789ab", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appendingPathComponent("he.tzf"))
        let archive = try gzip(Data("new".utf8))
        let file = modelFile(name: "new.tzf", archive: archive)
        StubURLProtocol.setBody(archive, forFile: "new.tzf.gz")

        try await store.ensureInstalled([file])

        #expect(FileManager.default.fileExists(atPath: old.path) == false)
        #expect(store.isInstalled(file))
    }

    @Test("Deleting one of two models keeps the shared voice detection file")
    func removeKeepsSharedFiles() throws {
        let model = TinyASRModelCatalog.hebrew
        try FileManager.default.createDirectory(at: store.revisionDir, withIntermediateDirectories: true)
        try Data("m".utf8).write(to: store.url(for: model.file))
        try Data("e".utf8).write(to: store.url(for: TinyASRModelCatalog.english.file))
        try Data("v".utf8).write(to: store.url(for: TinyASRModelCatalog.vad))
        #expect(store.isInstalled(model))

        try store.remove(model)

        #expect(store.isInstalled(model) == false)
        #expect(store.isInstalled(TinyASRModelCatalog.vad))
    }

    @Test("Deleting the last model also deletes the shared files")
    func removeLastModelRemovesSharedFiles() throws {
        let model = TinyASRModelCatalog.hebrew
        try FileManager.default.createDirectory(at: store.revisionDir, withIntermediateDirectories: true)
        for file in [model.file, TinyASRModelCatalog.vad, TinyASRModelCatalog.languageID] {
            try Data("x".utf8).write(to: store.url(for: file))
        }

        try store.remove(model)

        #expect(store.isInstalled(TinyASRModelCatalog.vad) == false)
        #expect(store.isInstalled(TinyASRModelCatalog.languageID) == false)
    }

    @Test("An install removes an old staging folder and keeps a new one")
    func removesStaleStaging() async throws {
        let fileManager = FileManager.default
        let stale = store.revisionDir.appendingPathComponent(".staging-stale", isDirectory: true)
        let fresh = store.revisionDir.appendingPathComponent(".staging-fresh", isDirectory: true)
        try fileManager.createDirectory(at: stale, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: fresh, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-TinyASRModelStore.stagingMaxAge - 60)
        try fileManager.setAttributes([.modificationDate: old], ofItemAtPath: stale.path)
        let archive = try gzip(Data("model".utf8))
        let file = modelFile(name: "staged.tzf", archive: archive)
        StubURLProtocol.setBody(archive, forFile: "staged.tzf.gz")

        try await store.ensureInstalled([file])

        #expect(fileManager.fileExists(atPath: stale.path) == false)
        #expect(fileManager.fileExists(atPath: fresh.path))
    }

    @Test("Two installs of the same file at the same time both succeed")
    func concurrentInstalls() async throws {
        let content = Data((0..<50_000).map { UInt8($0 % 199) })
        let archive = try gzip(content)
        let file = modelFile(name: "race.tzf", archive: archive)
        StubURLProtocol.setBody(archive, forFile: "race.tzf.gz")

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { [store] in try await store.ensureInstalled([file]) }
            }
            try await group.waitForAll()
        }

        #expect(try Data(contentsOf: store.url(for: file)) == content)
    }

    @Test("A damaged archive is an install failure")
    func damagedArchive() throws {
        let source = baseDir.appendingPathComponent("damaged.gz")
        var archive = try gzip(Data(repeating: 7, count: 50_000))
        archive.replaceSubrange(20..<40, with: Data(repeating: 0xFF, count: 20))
        try archive.write(to: source)

        #expect(throws: TinyASRError.self) {
            try TinyASRModelStore.gunzip(source, to: baseDir.appendingPathComponent("damaged.out"))
        }
    }
}
