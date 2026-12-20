import Foundation
import TOMLDecoder

/// Finds the sessions folder for tools that run outside the app.
///
/// Order: `--sessions-dir <path>` argument, then the
/// `TRANSCRIBEER_SESSIONS_DIR` environment variable, then `[paths]
/// sessions_dir` in `~/.transcribeer/config.toml` (the folder chosen in the
/// app's settings), then `~/.transcribeer/sessions`.
public enum SessionsLocation {
    public static let argument = "--sessions-dir"
    public static let environmentKey = "TRANSCRIBEER_SESSIONS_DIR"
    public static let defaultPath = "~/.transcribeer/sessions"

    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".transcribeer/config.toml")
    }

    public enum ArgumentError: LocalizedError, Equatable {
        case missingValue

        public var errorDescription: String? {
            "\(SessionsLocation.argument) needs a folder path."
        }
    }

    /// The sessions folder, with `~` expanded. Throws when the argument is
    /// present without a value.
    public static func resolve(
        arguments: [String],
        environment: [String: String],
        configURL: URL = defaultConfigURL,
    ) throws -> URL {
        let path = try argumentValue(arguments)
            ?? environment[environmentKey].flatMap { $0.isEmpty ? nil : $0 }
            ?? configuredPath(configURL)
            ?? defaultPath
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    private static func argumentValue(_ arguments: [String]) throws -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument.hasPrefix(Self.argument + "=") {
                let value = String(argument.dropFirst(Self.argument.count + 1))
                guard !value.isEmpty else { throw ArgumentError.missingValue }
                return value
            }
            guard argument == Self.argument else { continue }
            let next = index + 1
            guard next < arguments.count, !arguments[next].isEmpty else { throw ArgumentError.missingValue }
            return arguments[next]
        }
        return nil
    }

    private struct ConfigFile: Decodable {
        struct Paths: Decodable {
            var sessions_dir: String?
        }

        var paths: Paths?
    }

    /// `[paths] sessions_dir` from the app's config file, or `nil`.
    static func configuredPath(_ configURL: URL) -> String? {
        guard let data = try? Data(contentsOf: configURL),
              let config = try? TOMLDecoder().decode(ConfigFile.self, from: data),
              let path = config.paths?.sessions_dir,
              !path.isEmpty
        else { return nil }
        return path
    }
}
