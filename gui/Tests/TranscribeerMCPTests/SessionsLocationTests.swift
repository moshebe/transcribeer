import Foundation
import Testing
import TranscribeerSessions

struct SessionsLocationTests {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let noConfig = URL(fileURLWithPath: "/nonexistent/config-\(UUID().uuidString).toml")

    static func config(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).toml")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test("--sessions-dir wins over the environment and the config file")
    func argumentWins() throws {
        let config = try Self.config("[paths]\nsessions_dir = \"/from/config\"\n")
        defer { try? FileManager.default.removeItem(at: config) }
        let url = try SessionsLocation.resolve(
            arguments: ["--sessions-dir", "/from/argument"],
            environment: [SessionsLocation.environmentKey: "/from/env"],
            configURL: config,
        )
        #expect(url.path == "/from/argument")
        let equals = try SessionsLocation.resolve(
            arguments: ["--sessions-dir=/from/equals"], environment: [:], configURL: config,
        )
        #expect(equals.path == "/from/equals")
    }

    @Test("The environment wins over the config file")
    func environmentWins() throws {
        let config = try Self.config("[paths]\nsessions_dir = \"/from/config\"\n")
        defer { try? FileManager.default.removeItem(at: config) }
        let url = try SessionsLocation.resolve(
            arguments: [], environment: [SessionsLocation.environmentKey: "~/env-sessions"], configURL: config,
        )
        #expect(url.path == Self.home + "/env-sessions")
    }

    @Test("The folder chosen in the app's settings (config.toml) is used")
    func configFile() throws {
        let config = try Self.config(
            "[pipeline]\nmode = \"record+transcribe\"\n\n[paths]\nsessions_dir = \"~/Meetings\"\n",
        )
        defer { try? FileManager.default.removeItem(at: config) }
        let url = try SessionsLocation.resolve(arguments: [], environment: [:], configURL: config)
        #expect(url.path == Self.home + "/Meetings")
    }

    @Test("Without overrides, the default folder is used")
    func defaultFolder() throws {
        let url = try SessionsLocation.resolve(arguments: [], environment: [:], configURL: Self.noConfig)
        #expect(url.path == Self.home + "/.transcribeer/sessions")
    }

    @Test("--sessions-dir without a value is an error", arguments: [["--sessions-dir"], ["--sessions-dir="]])
    func missingValue(arguments: [String]) {
        #expect(throws: SessionsLocation.ArgumentError.missingValue) {
            try SessionsLocation.resolve(arguments: arguments, environment: [:], configURL: Self.noConfig)
        }
    }
}
