import Foundation
import Testing
import TranscribeerCore
@testable import TranscribeerApp

struct SessionAudioSidecarCleanupTests {
    /// A session with real audio files of the given lengths in seconds
    /// (`.caf` raw, `.m4a` compressed) and text files for other names.
    private static func makeSession(files: [String: Double]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-sidecar-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (filename, seconds) in files {
            let url = dir.appendingPathComponent(filename)
            if filename.hasSuffix(".caf") || filename.hasSuffix(".m4a") {
                try AudioFixtures.writeTone(to: url, seconds: seconds, sampleRate: 16_000)
            } else {
                try Data("{}".utf8).write(to: url)
            }
        }
        return dir
    }

    private static func size(_ dir: URL, _ name: String) -> UInt64 {
        SourceAudioFiles.byteCount(dir.appendingPathComponent(name))
    }

    @Test("Cleanup removes raw CAFs only when compressed source sidecars exist")
    func removesCaptureSidecarsWithCompressedReplacements() throws {
        let dir = try Self.makeSession(files: [
            "audio.m4a": 3,
            "audio.mic.caf": 3,
            "audio.sys.caf": 3,
            "audio.mic.m4a": 3,
            "audio.sys.m4a": 3,
            "timing.json": 0,
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let rawBytes = Self.size(dir, "audio.mic.caf") + Self.size(dir, "audio.sys.caf")

        let cleanup = SessionManager.removeCaptureAudioSidecars(in: dir)

        #expect(Set(cleanup.removedFiles) == Set(["audio.mic.caf", "audio.sys.caf"]))
        #expect(cleanup.bytesFreed == rawBytes)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.caf").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.sys.caf").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.m4a").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.sys.m4a").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("timing.json").path))
    }

    @Test("Cleanup keeps CAFs when only mixed audio exists")
    func keepsSidecarsWithoutCompressedReplacements() throws {
        let dir = try Self.makeSession(files: [
            "audio.m4a": 3,
            "audio.mic.caf": 3,
            "audio.sys.caf": 3,
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        let cleanup = SessionManager.removeCaptureAudioSidecars(in: dir)

        #expect(cleanup.removedFiles.isEmpty)
        #expect(cleanup.bytesFreed == 0)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.caf").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.sys.caf").path))
    }

    @Test("Cleanup removes only the source that has a compressed replacement")
    func removesSidecarsIndependently() throws {
        let dir = try Self.makeSession(files: [
            "audio.mic.caf": 3,
            "audio.sys.caf": 3,
            "audio.mic.m4a": 3,
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let micBytes = Self.size(dir, "audio.mic.caf")

        let cleanup = SessionManager.removeCaptureAudioSidecars(in: dir)

        #expect(cleanup.removedFiles == ["audio.mic.caf"])
        #expect(cleanup.bytesFreed == micBytes)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.caf").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.sys.caf").path))
    }

    /// Finding 3: a non-empty but short or unreadable compressed copy is not
    /// a replacement. The raw CAF stays.
    @Test("Cleanup keeps a CAF whose compressed copy is short or unreadable")
    func keepsCAFWhenCompressedCopyIsShort() throws {
        let dir = try Self.makeSession(files: [
            "audio.mic.caf": 10,
            "audio.mic.m4a": 4,
            "audio.sys.caf": 10,
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("not audio".utf8).write(to: dir.appendingPathComponent("audio.sys.m4a"))

        let cleanup = SessionManager.removeCaptureAudioSidecars(in: dir)

        #expect(cleanup.removedFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.mic.caf").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("audio.sys.caf").path))
    }
}
