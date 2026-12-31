import CaptureCore
import Foundation
import TranscribeerCore
import WhisperKit

/// Speech fixture gate (`make e2e`).
///
/// Runs every fixture in `tests/e2e/fixtures` through the transcription code
/// the app uses for a local session (`DualSourceTranscriber` →
/// `ChunkedTranscriber` → WhisperKit, then `TranscriptFormatter`), and fails
/// when a fixture's word error rate is above its `maxWER`.
///
/// `--engine tinyasr` runs the same fixtures through `TinyASRTranscriber`.
/// `--language auto` replaces each fixture's language, to check detection.
///
/// Usage: `swift run TranscribeerE2E --fixtures <dir> [--engine whisperkit|tinyasr]
/// [--model <name>] [--language <code>] [--filter <text>]`
@main
enum TranscribeerE2E {
    enum Engine: String {
        case whisperkit
        case tinyasr
    }

    struct Options {
        var fixtures: URL?
        var engine = Engine.whisperkit
        var model = "openai_whisper-tiny"
        var language: String?
        var filter: String?
    }

    static let usage = "usage: TranscribeerE2E --fixtures <dir> [--engine whisperkit|tinyasr] "
        + "[--model <whisperkit-model>] [--language <code>] [--filter <text>]"

    static func main() async {
        guard let options = parse(Array(CommandLine.arguments.dropFirst())), let root = options.fixtures else {
            print(usage)
            exit(2)
        }
        do {
            let fixtures = try SpeechFixture.discover(in: root, matching: options.filter)
            guard !fixtures.isEmpty else {
                print("error: no fixtures in \(root.path)")
                exit(1)
            }
            if options.engine == .whisperkit {
                try await ensureModel(options.model)
            }
            var failures = 0
            for fixture in fixtures {
                let passed = try await run(fixture, options: options)
                if !passed { failures += 1 }
            }
            print("\n\(fixtures.count) fixtures: \(fixtures.count - failures) passed, \(failures) failed")
            exit(failures == 0 ? 0 : 1)
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }

    static func parse(_ arguments: [String]) -> Options? {
        var options = Options()
        var iterator = arguments.makeIterator()
        while let flag = iterator.next() {
            guard let value = iterator.next() else { return nil }
            switch flag {
            case "--fixtures": options.fixtures = URL(fileURLWithPath: value, isDirectory: true)
            case "--engine":
                guard let engine = Engine(rawValue: value) else { return nil }
                options.engine = engine
            case "--model": options.model = value
            case "--language": options.language = value
            case "--filter": options.filter = value
            default: return nil
            }
        }
        return options
    }

    // MARK: - Model

    /// Download the model once before the fixtures run. The two sources of a
    /// session load WhisperKit in parallel, and two parallel downloads of the
    /// same model into the same folder can collide. The app downloads up front
    /// for the same reason (`TranscriptionService.ensureModelOnDisk`).
    static func ensureModel(_ model: String) async throws {
        let base = AppConfig.modelsDir
        if WhisperModelCache.folder(variant: model, repo: nil, downloadBase: base) != nil { return }
        print("downloading \(model) into \(base.path)")
        let started = Date()
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        _ = try await WhisperKit.download(variant: model, downloadBase: base, from: WhisperModelCache.defaultRepo)
        print(String(format: "downloaded in %.1fs", Date().timeIntervalSince(started)))
    }

    // MARK: - Fixture

    /// Transcribe one fixture and print its score. Returns `true` on pass.
    static func run(_ fixture: SpeechFixture, options: Options) async throws -> Bool {
        let session = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcribeer-e2e-\(fixture.name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: session) }
        for name in SpeechFixture.sessionFiles {
            let source = fixture.folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            try FileManager.default.copyItem(at: source, to: session.appendingPathComponent(name))
        }

        let language = options.language ?? fixture.metadata.language
        let started = Date()
        let output = switch options.engine {
        case .whisperkit:
            try await transcribeWhisperKit(session, language: language, model: options.model)
        case .tinyasr:
            try await transcribeTinyASR(session, language: language)
        }
        let elapsed = Date().timeIntervalSince(started)
        // Round-trip through the on-disk format, as the History view reads it.
        let transcript = TranscriptFormatter.formatDual(output.segments)
        let score = FixtureScore(
            expected: fixture.expected,
            transcript: TranscriptFormatter.parse(transcript),
            limit: fixture.metadata.maxWER,
        )
        report(fixture, score: score, elapsed: elapsed, transcript: transcript)
        return score.passed
    }

    static func transcribeWhisperKit(
        _ session: URL,
        language: String,
        model: String
    ) async throws -> DualSourceTranscriber.TranscriptionOutput {
        var cfg = AppConfig()
        cfg.language = language
        cfg.whisperModel = model
        // Speaker labels come from the mic/system split, not from SpeakerKit:
        // diarization would need a second model download.
        cfg.diarization = "off"
        return try await DualSourceTranscriber.transcribe(
            session: session,
            cfg: cfg,
            timing: try readTiming(session),
            budget: .standard,
        )
    }

    /// The models land in `~/.transcribeer/models/tinyasr` (the app's cache) on first run.
    static func transcribeTinyASR(
        _ session: URL,
        language: String
    ) async throws -> DualSourceTranscriber.TranscriptionOutput {
        let defaults = AppConfig()
        return try await TinyASRTranscriber.transcribe(
            session: session,
            options: .init(
                language: language,
                selfLabel: defaults.audio.selfLabel,
                otherLabel: defaults.audio.otherLabel,
            ),
            timing: try readTiming(session),
        )
    }

    /// Same rule as `TranscriptionService.readTiming`: no `timing.json` means
    /// both streams start at the same time.
    static func readTiming(_ session: URL) throws -> DualSourceTranscriber.TimingInfo {
        let url = session.appendingPathComponent("timing.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .init(micStartEpoch: nil, sysStartEpoch: nil)
        }
        let timing = try TimingMetadata.read(from: url)
        return .init(micStartEpoch: timing.micStartEpoch, sysStartEpoch: timing.sysStartEpoch)
    }

    static func report(_ fixture: SpeechFixture, score: FixtureScore, elapsed: TimeInterval, transcript: String) {
        let speakers = fixture.speakers
            .map { String(format: "%@ %.3f", $0, score.speakerWER[$0] ?? 1) }
            .joined(separator: ", ")
        print(String(
            format: "%@ %@ [%@] WER %.3f (limit %.2f) speakers: %@ time %.1fs",
            score.passed ? "PASS" : "FAIL",
            fixture.name,
            fixture.metadata.language,
            score.overallWER,
            score.limit,
            speakers,
            elapsed,
        ))
        guard !score.passed else { return }
        if !score.unexpectedSpeakers.isEmpty {
            print("  unexpected speakers: \(score.unexpectedSpeakers.joined(separator: ", "))")
        }
        print("  expected:")
        for turn in fixture.expected {
            print("    \(turn.speaker): \(turn.text)")
        }
        print("  transcript:")
        for line in transcript.components(separatedBy: "\n") {
            print("    \(line)")
        }
    }
}
