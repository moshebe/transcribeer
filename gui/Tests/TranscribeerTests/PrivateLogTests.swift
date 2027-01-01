import Foundation
import Testing

/// Meeting titles, window titles, participant names and tool error text are
/// private: `privacy: .public` would put them in plain text in the system
/// log, which other tools and sysdiagnose reports can read.
struct PrivateLogTests {
    static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // TranscribeerTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // gui
        .appendingPathComponent("Sources", isDirectory: true)

    /// Names of values that hold meeting content or tool output.
    static let contentNames = try? Regex(
        #"(?i)(title|fromButton|cleaned|joinedStr|leftStr|speakingStr|\bparticipant|displayName|\bnames\b|"#
            + #"result\.error|\bdetail\b|String\(reflecting: error\)|\bdescription \?\?)"#
    )
    static let publicValue = try? Regex(#"\\\((.{1,160}?), privacy: \.public\)"#)

    /// `file:line: expression` for each public log value that names content.
    static func publicContentLogs() throws -> [String] {
        let contentNames = try #require(contentNames)
        let publicValue = try #require(publicValue)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var hits: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                for match in line.matches(of: publicValue) {
                    let expression = String(line[match.range]).dropFirst(2)
                    // A count or a yes/no says nothing about the content.
                    let isMetadata = expression.contains(".count,") || expression.contains("!= nil")
                        || expression.contains(".isEmpty")
                    if !isMetadata, expression.contains(contentNames) {
                        hits.append("\(file.lastPathComponent):\(index + 1): \(expression)")
                    }
                }
            }
        }
        return hits
    }

    /// Files where a public error text holds no meeting content: local file
    /// and model errors that name only session IDs (dates), model names or
    /// settings. An error from a summary or transcription tool can hold its
    /// output, and an export error names a file titled after the meeting.
    static let publicErrorFiles: Set<String> = [
        "AppDelegate.swift",
        "CalendarEventReader.swift",
        "Config.swift",
        "DualSourceTranscriber.swift",
        "HebrewModelDownloader.swift",
        "ModelsDevService.swift",
        "RecordingRecovery.swift",
        "Session.swift",
        "SessionManager+DamagedMeta.swift",
        "SessionManager+Results.swift",
        "SpeechAnalyzerTranscriber.swift",
        "TinyASRModelService.swift",
        "TinyASRTranscriber.swift",
        "TranscriptionService+LanguageRouting.swift",
    ]

    /// `file:line` for each public error text outside `publicErrorFiles`.
    static func publicErrorLogs() throws -> [String] {
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var hits: [String] = []
        for case let file as URL in files
            where file.pathExtension == "swift" && !publicErrorFiles.contains(file.lastPathComponent) {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("localizedDescription, privacy: .public)") {
                hits.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
        return hits
    }

    @Test("Error text is public only in files where it holds no meeting content")
    func noPublicErrorText() throws {
        let hits = try Self.publicErrorLogs()
        #expect(hits.isEmpty, "public error text: \(hits)")
    }

    @Test("No meeting content or tool error text is logged as public")
    func noPublicContent() throws {
        let hits = try Self.publicContentLogs()
        #expect(hits.isEmpty, "public content logs: \(hits)")
    }
}
