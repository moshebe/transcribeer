import Foundation
import Testing
@testable import TranscribeerApp

struct ConfigBackupTests {
    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func unreadableConfigIsBackedUpBeforeSave() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.toml")
        let broken = Data("[transcription\nlanguage = \"he\"\n".utf8)
        try broken.write(to: path)

        let cfg = ConfigManager.load(from: path)
        #expect(cfg == AppConfig())

        // The next save writes defaults; the backup must still hold the user's bytes.
        ConfigManager.save(cfg, to: path)
        let backup = ConfigManager.backupPath(for: path)
        #expect(try Data(contentsOf: backup) == broken)

        // A load of the saved defaults parses, so it must not touch the backup.
        _ = ConfigManager.load(from: path)
        #expect(try Data(contentsOf: backup) == broken)
    }

    @Test func newerUnreadableConfigReplacesBackup() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.toml")
        let backup = ConfigManager.backupPath(for: path)
        try Data("old = [".utf8).write(to: backup)
        let broken = Data("new = [".utf8)
        try broken.write(to: path)

        _ = ConfigManager.load(from: path)
        #expect(try Data(contentsOf: backup) == broken)
    }

    @Test func validOrMissingConfigMakesNoBackup() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.toml")
        let backup = ConfigManager.backupPath(for: path)

        _ = ConfigManager.load(from: path)
        #expect(!FileManager.default.fileExists(atPath: backup.path))

        try Data("[transcription]\nlanguage = \"en\"\n".utf8).write(to: path)
        #expect(ConfigManager.load(from: path).language == "en")
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }
}
