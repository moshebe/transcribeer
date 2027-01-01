import Foundation
import Testing
@testable import TranscribeerCore

/// Speaker labels for the microphone track: "You" for a call with one voice
/// at the microphone, the diarizer's labels for several voices or a room
/// with mic diarization on, and a neutral label for a room without it.
/// A diarization error never loses the text.
struct MicSpeakerLabelTests {
    private static let micURL = URL(fileURLWithPath: "/tmp/mic.caf")
    private static let sysURL = URL(fileURLWithPath: "/tmp/sys.caf")

    private struct DiarizerBroke: Error {}

    // MARK: - WhisperKit path (transcribeDual)

    @Test("Mic only, diarization off: mic lines are not called You")
    func micOnlyIsNeutral() async throws {
        let result = try await transcribeDual(sys: nil, diarizeMic: false) { _, _ in [] }
        #expect(result.map(\.speaker) == ["Speaker", "Speaker"])
    }

    @Test("Mic and silent system audio, diarization off: mic lines are not called You")
    func silentSysIsNeutral() async throws {
        let result = try await transcribeDual(sys: Self.sysURL, sysText: nil, diarizeMic: false) { _, _ in [] }
        #expect(result.map(\.speaker) == ["Speaker", "Speaker"])
    }

    @Test("A call (speech on both tracks), diarization off: You and Them as before")
    func callKeepsYouAndThem() async throws {
        let result = try await transcribeDual(sys: Self.sysURL, diarizeMic: false) { _, _ in [] }
        #expect(result.map(\.speaker) == ["You", "Them", "You"])
    }

    @Test("A call with a diarization error keeps the transcript, labelled as with the setting off")
    func diarizationErrorKeepsText() async throws {
        let result = try await transcribeDual(sys: Self.sysURL, diarizeMic: true) { _, _ in
            throw DiarizerBroke()
        }
        #expect(result.map(\.text) == ["hello", "hi", "world"])
        #expect(result.map(\.speaker) == ["You", "Them", "You"])
    }

    @Test("A room with a diarization error keeps the transcript with the neutral label")
    func roomDiarizationErrorIsNeutral() async throws {
        let result = try await transcribeDual(sys: nil, diarizeMic: true) { _, _ in
            throw DiarizerBroke()
        }
        #expect(result.map(\.speaker) == ["Speaker", "Speaker"])
    }

    @Test("A room where the diarizer finds no speaker keeps the transcript with the neutral label")
    func emptyDiarizationKeepsText() async throws {
        let result = try await transcribeDual(sys: nil, diarizeMic: true) { _, _ in [] }
        #expect(result.map(\.speaker) == ["Speaker", "Speaker"])
    }

    // MARK: - Shared rules (labelAndMerge)

    @Test("A call with two real voices at the mic: the diarizer's labels, system stays Them")
    func diarizedLabels() async throws {
        var calledURL: URL?
        let result = try await DualSourceTranscriber.labelAndMerge(
            micSegments: Self.micSegments,
            sysSegments: [TranscriptSegment(start: 1, end: 2, text: "hi")],
            micURL: Self.micURL,
            timing: .init(micStartEpoch: 10, sysStartEpoch: 10),
            options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: true, numSpeakers: 3)
        ) { url, count in
            calledURL = url
            #expect(count == 3)
            return [
                DiarSegment(start: 0, end: 0.5, speaker: "Speaker 0"),
                DiarSegment(start: 0.5, end: 3, speaker: "Speaker 1"),
            ]
        }
        #expect(calledURL == Self.micURL)
        #expect(result.map(\.speaker) == ["Speaker 0", "Them", "Speaker 1"])
    }

    @Test(
        "A call: one main voice with small rests is You; more than 10% for the rests keeps the diarizer's labels",
        arguments: [
            (restSeconds: 9.0, expected: ["You", "Them", "You"]),
            (restSeconds: 11.0, expected: ["Speaker 0", "Them", "Speaker 1"]),
        ]
    )
    func singleVoiceLimit(restSeconds: Double, expected: [String]) async throws {
        // 100 s of speech: "Speaker 0" holds 100 - rest, two noise clusters share the rest.
        let diar = [
            DiarSegment(start: 0, end: 1, speaker: "Speaker 0"),
            DiarSegment(start: 1, end: 1 + restSeconds / 2, speaker: "Speaker 1"),
            DiarSegment(start: 20, end: 20 + restSeconds / 2, speaker: "Speaker 1"),
            DiarSegment(start: 40, end: 139 - restSeconds, speaker: "Speaker 0"),
        ]
        let result = try await DualSourceTranscriber.labelAndMerge(
            micSegments: [
                TranscriptSegment(start: 0, end: 0.8, text: "a"),
                TranscriptSegment(start: 1.2, end: 2, text: "b"),
            ],
            sysSegments: [TranscriptSegment(start: 1, end: 1.1, text: "c")],
            micURL: Self.micURL,
            timing: .init(micStartEpoch: 0, sysStartEpoch: 0),
            options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: true)
        ) { _, _ in diar }
        #expect(result.map(\.speaker) == expected)
    }

    @Test("A room with one voice keeps the diarizer's label: the user may not be the speaker")
    func roomSingleVoiceKeepsDiarizerLabel() async throws {
        let result = try await DualSourceTranscriber.labelAndMerge(
            micSegments: Self.micSegments,
            sysSegments: nil,
            micURL: Self.micURL,
            timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
            options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: true)
        ) { _, _ in [DiarSegment(start: 0, end: 3, speaker: "Speaker 0")] }
        #expect(result.map(\.speaker) == ["Speaker 0", "Speaker 0"])
    }

    @Test("The separation stage reaches the caller with diarization on, never with it off")
    func separationStageCallback() async throws {
        for diarizeMic in [true, false] {
            let stages = StageCount()
            _ = try await DualSourceTranscriber.labelAndMerge(
                micSegments: Self.micSegments,
                sysSegments: nil,
                micURL: Self.micURL,
                timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
                options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: diarizeMic),
                // Like `DiarizationService.diarize`: the work runs inside a gate.
                diarize: { _, _ in try await DiarizationGate().run { [] } },
                onSeparationStage: { stages.add($0) }
            )
            #expect(stages.all == (diarizeMic ? [.running] : []))
        }
    }

    @Test("Diarization off: the diarizer is not called")
    func diarizationOffSkipsDiarizer() async throws {
        let result = try await DualSourceTranscriber.labelAndMerge(
            micSegments: Self.micSegments,
            sysSegments: nil,
            micURL: Self.micURL,
            timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
            options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: false)
        ) { _, _ in
            Issue.record("diarizer called with diarization off")
            return []
        }
        #expect(result.count == 2)
    }

    @Test("A cancel during diarization throws, so a stopped job stays stopped")
    func cancelDuringDiarizationThrows() async {
        await #expect(throws: CancellationError.self) {
            _ = try await DualSourceTranscriber.labelAndMerge(
                micSegments: Self.micSegments,
                sysSegments: nil,
                micURL: Self.micURL,
                timing: .init(micStartEpoch: 0, sysStartEpoch: nil),
                options: .init(selfLabel: "You", otherLabel: "Them", diarizeMic: true)
            ) { _, _ in
                throw CancellationError()
            }
        }
    }

    @Test("Custom self and other labels are used for a call")
    func customLabels() async throws {
        let result = try await DualSourceTranscriber.labelAndMerge(
            micSegments: [TranscriptSegment(start: 0, end: 1, text: "a")],
            sysSegments: [TranscriptSegment(start: 2, end: 3, text: "b")],
            micURL: Self.micURL,
            timing: .init(micStartEpoch: 0, sysStartEpoch: 0),
            options: .init(selfLabel: "Me", otherLabel: "Remote", diarizeMic: false)
        )
        #expect(result.map(\.speaker) == ["Me", "Remote"])
    }

    // MARK: - Helpers

    private static let micSegments = [
        TranscriptSegment(start: 0, end: 0.4, text: "hello"),
        TranscriptSegment(start: 2, end: 3, text: "world"),
    ]

    /// Runs `transcribeDual` with fake chunk transcription and diarization.
    /// `sysText` nil means the system track has no speech.
    private func transcribeDual(
        sys: URL?,
        sysText: String? = "hi",
        diarizeMic: Bool,
        diarize: @escaping (URL, Int?) async throws -> [DiarSegment]
    ) async throws -> [LabeledSegment] {
        try await dualSourceTranscriberMockLock.withLock {
            let originalDiarize = DualSourceTranscriber.diarizeFunc
            let originalTranscribe = DualSourceTranscriber.transcribeChunkFunc
            let originalAudible = DualSourceTranscriber.ensureAudibleFunc
            defer {
                DualSourceTranscriber.diarizeFunc = originalDiarize
                DualSourceTranscriber.transcribeChunkFunc = originalTranscribe
                DualSourceTranscriber.ensureAudibleFunc = originalAudible
            }
            DualSourceTranscriber.transcribeChunkFunc = { url, _, _, _, _, _, _ in
                if url == Self.micURL {
                    return ChunkedTranscriber.TranscriptionOutput(segments: Self.micSegments, detectedLanguage: nil)
                }
                let segments = sysText.map { [TranscriptSegment(start: 1, end: 1.5, text: $0)] } ?? []
                return ChunkedTranscriber.TranscriptionOutput(segments: segments, detectedLanguage: nil)
            }
            DualSourceTranscriber.ensureAudibleFunc = { _ in }
            DualSourceTranscriber.diarizeFunc = diarize

            var cfg = AppConfig()
            cfg.audio.selfLabel = "You"
            cfg.audio.otherLabel = "Them"
            cfg.audio.diarizeMicMultiuser = diarizeMic
            let output = try await DualSourceTranscriber.transcribeDual(
                mic: Self.micURL,
                sys: sys,
                timing: .init(micStartEpoch: 0, sysStartEpoch: sys == nil ? nil : 0),
                cfg: cfg,
                progress: .init(mic: nil, sys: nil)
            )
            return output.segments
        }
    }
}

private final class StageCount: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [DiarizationGate.Stage] = []
    var all: [DiarizationGate.Stage] { lock.withLock { stages } }
    func add(_ stage: DiarizationGate.Stage) { lock.withLock { stages.append(stage) } }
}
