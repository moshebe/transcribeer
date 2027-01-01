import Foundation
import Testing
@testable import TranscribeerCore

struct DualSourceTranscriberTests {
    // MARK: - labelAndMerge, diarization off

    @Test("Mic-only segments get the neutral label: no system speech means no call")
    func micOnly() async throws {
        let mic = [
            TranscriptSegment(start: 0, end: 2, text: "Hello"),
            TranscriptSegment(start: 3, end: 5, text: "World"),
        ]
        let result = try await labelAndMerge(
            mic: mic,
            sys: nil,
            timing: .init(micStartEpoch: 0, sysStartEpoch: nil)
        )
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.speaker == DualSourceTranscriber.neutralLabel })
        #expect(result[0].start == 0)
        #expect(result[1].start == 3)
    }

    @Test(
        "A missing stream epoch does not shift the present stream",
        arguments: [
            DualSourceTranscriber.TimingInfo(micStartEpoch: 1_794_229_599.25, sysStartEpoch: nil),
            DualSourceTranscriber.TimingInfo(micStartEpoch: nil, sysStartEpoch: 1_794_229_599.25),
        ]
    )
    func singleStreamWithUnixEpoch(timing: DualSourceTranscriber.TimingInfo) async throws {
        let segs = [TranscriptSegment(start: 3, end: 4, text: "Hey")]
        let result = try await labelAndMerge(
            mic: timing.micStartEpoch == nil ? nil : segs,
            sys: timing.sysStartEpoch == nil ? nil : segs,
            timing: timing
        )
        #expect(result.map(\.start) == [3])
    }

    @Test("Sys-only segments are all tagged other")
    func sysOnly() async throws {
        let sys = [
            TranscriptSegment(start: 0, end: 2, text: "Hi there"),
        ]
        let result = try await labelAndMerge(
            mic: nil,
            sys: sys,
            timing: .init(micStartEpoch: nil, sysStartEpoch: 20)
        )
        #expect(result.count == 1)
        #expect(result[0].speaker == "Them")
    }

    @Test("Mic starts later than sys: sys gets zero offset, mic is shifted forward")
    func micLaterOffset() async throws {
        let mic = [TranscriptSegment(start: 0, end: 1, text: "A")]
        let sys = [TranscriptSegment(start: 0, end: 1, text: "B")]
        // mic starts at t=5, sys starts at t=3 → sessionStart = 3
        // micOffset = 2, sysOffset = 0
        let result = try await labelAndMerge(
            mic: mic,
            sys: sys,
            timing: .init(micStartEpoch: 5, sysStartEpoch: 3)
        )
        #expect(result.count == 2)
        let micSeg = result.first { $0.speaker == "You" }
        let sysSeg = result.first { $0.speaker == "Them" }
        #expect(micSeg?.start == 2)
        #expect(sysSeg?.start == 0)
    }

    @Test("Sys starts later than mic: mic gets zero offset, sys is shifted forward")
    func sysLaterOffset() async throws {
        let mic = [TranscriptSegment(start: 0, end: 1, text: "A")]
        let sys = [TranscriptSegment(start: 0, end: 1, text: "B")]
        // mic starts at t=2, sys starts at t=7 → sessionStart = 2
        // micOffset = 0, sysOffset = 5
        let result = try await labelAndMerge(
            mic: mic,
            sys: sys,
            timing: .init(micStartEpoch: 2, sysStartEpoch: 7)
        )
        let micSeg = result.first { $0.speaker == "You" }
        let sysSeg = result.first { $0.speaker == "Them" }
        #expect(micSeg?.start == 0)
        #expect(sysSeg?.start == 5)
    }

    @Test("Interleave sorts by start time")
    func interleaveByStart() async throws {
        let mic = [
            TranscriptSegment(start: 5, end: 6, text: "mic late"),
        ]
        let sys = [
            TranscriptSegment(start: 1, end: 2, text: "sys early"),
        ]
        let result = try await labelAndMerge(
            mic: mic,
            sys: sys,
            timing: .init(micStartEpoch: 0, sysStartEpoch: 0)
        )
        #expect(result.map(\.speaker) == ["Them", "You"])
    }

    @Test("Tie on start time prefers mic (self) first")
    func tiePrefersMic() async throws {
        let mic = [TranscriptSegment(start: 1, end: 2, text: "mic")]
        let sys = [TranscriptSegment(start: 1, end: 2, text: "sys")]
        let result = try await labelAndMerge(
            mic: mic,
            sys: sys,
            timing: .init(micStartEpoch: 0, sysStartEpoch: 0)
        )
        #expect(result.map(\.speaker) == ["You", "Them"])
    }

    @Test("Missing timing defaults to epoch 0 for both streams")
    func missingTimingDefaultsToZero() async throws {
        let mic = [TranscriptSegment(start: 2, end: 3, text: "A")]
        let sys = [TranscriptSegment(start: 1, end: 2, text: "B")]
        let result = try await labelAndMerge(
            mic: mic,
            sys: sys,
            timing: .init(micStartEpoch: nil, sysStartEpoch: nil)
        )
        #expect(result.count == 2)
        // No offset applied since both default to 0.
        #expect(result.map(\.start) == [1, 2])
    }

    // MARK: - formatDual

    @Test("formatDual merges consecutive same-speaker lines")
    func formatDualMergesConsecutive() {
        let segments = [
            LabeledSegment(start: 0, end: 2, speaker: "You", text: "Hello"),
            LabeledSegment(start: 2, end: 4, speaker: "You", text: "world"),
            LabeledSegment(start: 5, end: 7, speaker: "Them", text: "Hi"),
        ]
        let formatted = TranscriptFormatter.formatDual(segments)
        #expect(formatted.contains("[00:00 -> 00:04] You: Hello world"))
        #expect(formatted.contains("[00:05 -> 00:07] Them: Hi"))
    }

    @Test("formatDual splits long same-speaker runs at maxMergedDuration")
    func formatDualCapsMergedRun() {
        let segments = (0..<10).map { index in
            LabeledSegment(start: Double(index * 20), end: Double(index * 20 + 20), speaker: "You", text: "s\(index)")
        }
        let lines = TranscriptFormatter.parse(TranscriptFormatter.formatDual(segments))
        #expect(lines.count == 4)
        #expect(lines.allSatisfy { $0.end - $0.start <= TranscriptFormatter.maxMergedDuration })
        #expect(lines.map(\.text).joined(separator: " ") == (0..<10).map { "s\($0)" }.joined(separator: " "))
    }

    @Test("formatDual uses configured labels directly")
    func formatDualUsesCustomLabels() {
        let segments = [
            LabeledSegment(start: 0, end: 1, speaker: "Alice", text: "Hey"),
            LabeledSegment(start: 1, end: 2, speaker: "Bob", text: "Yo"),
        ]
        let formatted = TranscriptFormatter.formatDual(segments)
        #expect(formatted.contains("Alice:"))
        #expect(formatted.contains("Bob:"))
    }

    @Test("Empty segments produce empty string")
    func formatDualEmpty() {
        #expect(TranscriptFormatter.formatDual([]).isEmpty)
    }

    // MARK: - Diarization invocation

    @Test("Diarization respects the mic-multiuser config flag")
    func diarizationRespectsConfigFlag() async throws {
        try await dualSourceTranscriberMockLock.withLock {
        let originalDiarize = DualSourceTranscriber.diarizeFunc
        let originalTranscribe = DualSourceTranscriber.transcribeChunkFunc
        let originalAudible = DualSourceTranscriber.ensureAudibleFunc
        defer {
            DualSourceTranscriber.diarizeFunc = originalDiarize
            DualSourceTranscriber.transcribeChunkFunc = originalTranscribe
            DualSourceTranscriber.ensureAudibleFunc = originalAudible
        }

        DualSourceTranscriber.transcribeChunkFunc = { _, _, _, _, _, _, _ in
            chunkOutput([
                TranscriptSegment(start: 0, end: 0.4, text: "hello"),
                TranscriptSegment(start: 0.6, end: 1, text: "world"),
            ])
        }
        DualSourceTranscriber.ensureAudibleFunc = { _ in }

        // 1. Disabled — diarization should not be called.
        var wasCalled = false
        DualSourceTranscriber.diarizeFunc = { _, _ in
            wasCalled = true
            return []
        }
        var cfg = AppConfig()
        cfg.audio.diarizeMicMultiuser = false

        _ = try await DualSourceTranscriber.transcribeDual(
            mic: URL(fileURLWithPath: "/tmp/mic.caf"),
            sys: nil,
            timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
            cfg: cfg,
            progress: .init(mic: nil, sys: nil)
        )
        #expect(!wasCalled)

        // 2. Enabled — diarization should be called on mic only.
        var calledURL: URL?
        DualSourceTranscriber.diarizeFunc = { url, _ in
            calledURL = url
            return [
                DiarSegment(start: 0, end: 0.5, speaker: "Speaker 1"),
                DiarSegment(start: 0.5, end: 1, speaker: "Speaker 2"),
            ]
        }
        cfg.audio.diarizeMicMultiuser = true
        cfg.audio.selfLabel = "You"
        cfg.audio.otherLabel = "Them"

        let micURL = URL(fileURLWithPath: "/tmp/mic.caf")
        let result = try await DualSourceTranscriber.transcribeDual(
            mic: micURL,
            sys: nil,
            timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
            cfg: cfg,
            progress: .init(mic: nil, sys: nil)
        )
        #expect(calledURL == micURL)
        #expect(result.segments.count == 2)
        #expect(result.segments[0].speaker == "Speaker 1")
        #expect(result.segments[1].speaker == "Speaker 2")

        // 3. Interleave with sys — diarized mic + sys together. Two real
        // voices at the mic, so the diarizer's labels stay in a call.
        DualSourceTranscriber.diarizeFunc = { _, _ in
            [
                DiarSegment(start: 0, end: 2, speaker: "Alice"),
                DiarSegment(start: 2, end: 4, speaker: "Bob"),
            ]
        }
        DualSourceTranscriber.transcribeChunkFunc = { url, _, _, _, _, _, _ in
            if url.path.contains("mic") {
                return chunkOutput([TranscriptSegment(start: 0, end: 2, text: "hello")])
            }
            return chunkOutput([TranscriptSegment(start: 1, end: 3, text: "hi")])
        }

        let interleaved = try await DualSourceTranscriber.transcribeDual(
            mic: URL(fileURLWithPath: "/tmp/mic.caf"),
            sys: URL(fileURLWithPath: "/tmp/sys.caf"),
            timing: .init(micStartEpoch: 0, sysStartEpoch: 0),
            cfg: cfg,
            progress: .init(mic: nil, sys: nil)
        )
        #expect(interleaved.segments.count == 2)
        #expect(interleaved.segments[0].speaker == "Alice")
        #expect(interleaved.segments[0].text == "hello")
        #expect(interleaved.segments[1].speaker == "Them")
        #expect(interleaved.segments[1].text == "hi")
        }
    }

    // MARK: - Budget + detected language propagation

    @Test("Dual path forwards the caller's budget to the chunk transcriber")
    func dualPathForwardsBudget() async throws {
        try await dualSourceTranscriberMockLock.withLock {
        let original = DualSourceTranscriber.transcribeChunkFunc
        let originalAudible = DualSourceTranscriber.ensureAudibleFunc
        defer {
            DualSourceTranscriber.transcribeChunkFunc = original
            DualSourceTranscriber.ensureAudibleFunc = originalAudible
        }
        DualSourceTranscriber.ensureAudibleFunc = { _ in }

        let seen = SendableBox<TranscriptionBudget?>(nil)
        DualSourceTranscriber.transcribeChunkFunc = { _, _, _, _, _, budget, _ in
            seen.value = budget
            return chunkOutput([TranscriptSegment(start: 0, end: 1, text: "hi")])
        }

        _ = try await DualSourceTranscriber.transcribeDual(
            mic: URL(fileURLWithPath: "/tmp/mic.caf"),
            sys: nil,
            timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
            cfg: AppConfig(),
            budget: .performance,
            progress: .init(mic: nil, sys: nil)
        )

        #expect(seen.value == .performance)
        }
    }

    @Test("Dual path propagates the detected language from chunk output")
    func dualPathPropagatesDetectedLanguage() async throws {
        try await dualSourceTranscriberMockLock.withLock {
        let original = DualSourceTranscriber.transcribeChunkFunc
        let originalAudible = DualSourceTranscriber.ensureAudibleFunc
        defer {
            DualSourceTranscriber.transcribeChunkFunc = original
            DualSourceTranscriber.ensureAudibleFunc = originalAudible
        }
        DualSourceTranscriber.ensureAudibleFunc = { _ in }

        DualSourceTranscriber.transcribeChunkFunc = { url, _, _, _, _, _, _ in
            chunkOutput(
                [TranscriptSegment(start: 0, end: 1, text: "hola")],
                language: url.path.contains("mic") ? "es" : nil
            )
        }

        let output = try await DualSourceTranscriber.transcribeDual(
            mic: URL(fileURLWithPath: "/tmp/mic.caf"),
            sys: URL(fileURLWithPath: "/tmp/sys.caf"),
            timing: .init(micStartEpoch: 0, sysStartEpoch: 0),
            cfg: AppConfig(),
            progress: .init(mic: nil, sys: nil)
        )

        #expect(output.detectedLanguage == "es")
        }
    }

    @Test("Compressed source sidecars trigger the dual-source path")
    func compressedSidecarsTriggerDualPath() async throws {
        try await dualSourceTranscriberMockLock.withLock {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("transcribeer-compressed-sidecars-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try Data("mic".utf8).write(to: SourceAudioFiles.compressedURL(in: dir, source: .mic))
            try Data("sys".utf8).write(to: SourceAudioFiles.compressedURL(in: dir, source: .sys))

            let originalTranscribe = DualSourceTranscriber.transcribeChunkFunc
            let originalAudible = DualSourceTranscriber.ensureAudibleFunc
            defer {
                DualSourceTranscriber.transcribeChunkFunc = originalTranscribe
                DualSourceTranscriber.ensureAudibleFunc = originalAudible
            }
            DualSourceTranscriber.transcribeChunkFunc = { url, _, _, _, _, _, _ in
                if url.lastPathComponent.contains("mic") {
                    return chunkOutput([TranscriptSegment(start: 0, end: 1, text: "mic")])
                }
                return chunkOutput([TranscriptSegment(start: 1, end: 2, text: "sys")])
            }
            DualSourceTranscriber.ensureAudibleFunc = { _ in }

            var cfg = AppConfig()
            cfg.audio.selfLabel = "You"
            cfg.audio.otherLabel = "Them"

            let result = try await DualSourceTranscriber.transcribe(
                session: dir,
                cfg: cfg,
                timing: .init(micStartEpoch: 0, sysStartEpoch: 0)
            )

            #expect(result.segments.map(\.speaker) == ["You", "Them"])
            #expect(result.segments.map(\.text) == ["mic", "sys"])
        }
    }
}

/// Builds a chunk-transcriber output from plain segments for seam mocks.
/// `labelAndMerge` with diarization off and the labels "You" and "Them".
private func labelAndMerge(
    mic: [TranscriptSegment]?,
    sys: [TranscriptSegment]?,
    timing: DualSourceTranscriber.TimingInfo
) async throws -> [LabeledSegment] {
    try await DualSourceTranscriber.labelAndMerge(
        micSegments: mic,
        sysSegments: sys,
        micURL: nil,
        timing: timing,
        options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: false)
    )
}

private func chunkOutput(
    _ segments: [TranscriptSegment],
    language: String? = nil
) -> ChunkedTranscriber.TranscriptionOutput {
    ChunkedTranscriber.TranscriptionOutput(segments: segments, detectedLanguage: language)
}

/// Minimal actor-free mutable box for capturing values from `@Sendable` seams.
private final class SendableBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
