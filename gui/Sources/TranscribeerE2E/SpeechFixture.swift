import Foundation

/// One speech fixture: a session folder skeleton plus the text it must give.
///
/// Layout of `tests/e2e/fixtures/<name>/`:
/// - `fixture.json`: `{"language": "en", "maxWER": 0.15, "source": "..."}`
/// - `expected.txt`: one `Label: text` line per turn, in time order
/// - session audio with the names a real session uses: `audio.m4a` (one
///   source), or `audio.mic.m4a` + `audio.sys.m4a` + `timing.json` (two sources)
struct SpeechFixture {
    struct Metadata: Decodable {
        let language: String
        let maxWER: Double
        let source: String?
    }

    struct Turn: Equatable {
        let speaker: String
        let text: String
    }

    enum LoadError: LocalizedError {
        case missingFile(URL)
        case badExpectedLine(URL, line: Int)
        case noAudio(URL)

        var errorDescription: String? {
            switch self {
            case let .missingFile(url): "missing \(url.lastPathComponent) in \(url.deletingLastPathComponent().path)"
            case let .badExpectedLine(url, line): "\(url.path):\(line) is not 'Label: text'"
            case let .noAudio(url): "no session audio in \(url.path)"
            }
        }
    }

    /// Files copied into the temporary session folder, when present.
    static let sessionFiles = ["audio.m4a", "audio.mic.m4a", "audio.sys.m4a", "timing.json"]

    let name: String
    let folder: URL
    let metadata: Metadata
    let expected: [Turn]

    /// Speakers in `expected`, in first-seen order.
    var speakers: [String] {
        expected.map(\.speaker).reduce(into: []) { seen, speaker in
            if !seen.contains(speaker) { seen.append(speaker) }
        }
    }

    static func load(from folder: URL) throws -> Self {
        let fileManager = FileManager.default
        let metadataURL = folder.appendingPathComponent("fixture.json")
        let expectedURL = folder.appendingPathComponent("expected.txt")
        for url in [metadataURL, expectedURL] where !fileManager.fileExists(atPath: url.path) {
            throw LoadError.missingFile(url)
        }
        let hasAudio = sessionFiles.filter { $0.hasPrefix("audio") }.contains { name in
            fileManager.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
        guard hasAudio else { throw LoadError.noAudio(folder) }

        let metadata = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: metadataURL))
        let text = try String(contentsOf: expectedURL, encoding: .utf8)
        return Self(
            name: folder.lastPathComponent,
            folder: folder,
            metadata: metadata,
            expected: try parseExpected(text, url: expectedURL)
        )
    }

    static func parseExpected(_ text: String, url: URL) throws -> [Turn] {
        var turns: [Turn] = []
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard let colon = line.firstIndex(of: ":") else {
                throw LoadError.badExpectedLine(url, line: index + 1)
            }
            let speaker = line[..<colon].trimmingCharacters(in: .whitespaces)
            let body = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !speaker.isEmpty, !body.isEmpty else {
                throw LoadError.badExpectedLine(url, line: index + 1)
            }
            turns.append(Turn(speaker: speaker, text: body))
        }
        return turns
    }

    /// Every fixture folder below `root`, sorted by name.
    static func discover(in root: URL, matching filter: String?) throws -> [Self] {
        let entries = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
        )
        return try entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { filter.map($0.lastPathComponent.contains) ?? true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map(load(from:))
    }
}
