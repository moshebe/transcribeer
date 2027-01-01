import Foundation
import Testing
import TranscribeerSessions
@testable import TranscribeerCore

/// "Fix Speakers": the plan (exact from segments.json, or split of the saved
/// lines), and the labels it gives with a fake diarizer.
struct SpeakerFixTests {
    private static let micURL = URL(fileURLWithPath: "/tmp/audio.mic.caf")
    private static let options = DualSourceTranscriber.SpeakerOptions(
        selfLabel: "You", otherLabel: "Them", diarizeMic: false
    )

    /// A room meeting saved before the fix: every microphone line is "You".
    private static let oldRoom = """
    [00:00 -> 00:10] You: one two three four five six seven eight nine ten
    [00:10 -> 00:20] You: alpha beta gamma delta epsilon zeta eta theta iota kappa
    """

    private static func voices(_ parts: [(Double, Double, String)]) -> DualSourceTranscriber.Diarizer {
        { _, _ in parts.map { DiarSegment(start: $0.0, end: $0.1, speaker: $0.2) } }
    }

    private static func fix(
        _ plan: SpeakerFix.Plan,
        offset: Double,
        _ diarize: @escaping DualSourceTranscriber.Diarizer,
    ) async throws -> [LabeledSegment] {
        try await SpeakerFix.run(plan, micURL: micURL, micOffset: offset, options: options, diarize: diarize)
    }

    private static func plan(_ transcript: String, segments: SessionSegments? = nil, mic: Bool = true)
        -> Result<SpeakerFix.Plan, SpeakerFix.Unavailable> {
        SpeakerFix.plan(transcript: transcript, segments: segments, hasMicAudio: mic, selfLabel: "You")
    }

    @Test("The other side keeps its lines when its label in Settings changed after the transcription")
    func changedOtherLabel() async throws {
        let call = "[00:00 -> 00:10] You: one two three four five six seven eight nine ten\n"
            + "[00:10 -> 00:20] Client: fine thanks and how are you today my friend"
        let fixed = try await Self.fix(
            try Self.plan(call).get(),
            offset: 0,
            Self.voices([(0, 5, "Speaker 0"), (5, 20, "Speaker 1")]),
        )
        #expect(fixed.filter { $0.speaker == "Client" }.map(\.text) == ["fine thanks and how are you today my friend"])
        #expect(Set(fixed.map(\.speaker)) == ["Speaker 0", "Speaker 1", "Client"])
    }

    @Test("Only an old transcript with nothing but separated voices needs a silent other side")
    func separatedVoicesOnly() throws {
        let voices = "[00:00 -> 00:04] Speaker 1: hello there\n[00:04 -> 00:08] Speaker 2: hi"
        #expect(SpeakerFix.needsSilentOtherSide(try Self.plan(voices).get()))
        #expect(!SpeakerFix.needsSilentOtherSide(try Self.plan(Self.oldRoom).get()))
    }

    // MARK: - Plan

    @Test("No transcript, no microphone file, or no microphone line: off, with a reason")
    func unavailable() {
        #expect(Self.plan("  \n") == .failure(.noTranscript))
        #expect(Self.plan(Self.oldRoom, mic: false) == .failure(.noMicAudio))
        #expect(Self.plan("[00:00 -> 00:04] Them: hello there") == .failure(.noMicLines))
        #expect(!SpeakerFix.Unavailable.notMappable.reason.isEmpty)
    }

    @Test("A transcript edited into lines without times can't be mapped")
    func editedIsOff() {
        #expect(Self.plan("Just some notes I pasted.\nMore notes.") == .failure(.notMappable))
        #expect(Self.plan(Self.oldRoom + "\nA line I added by hand.") == .failure(.notMappable))
        let backwards = "[00:10 -> 00:12] You: later\n[00:02 -> 00:04] You: earlier"
        #expect(Self.plan(backwards) == .failure(.notMappable))
    }

    @Test("segments.json whose words match the transcript: label the segments again")
    func exactPlan() {
        let segments = SessionSegments(segments: [
            .init(source: .mic, start: 0, end: 4, text: "one two three four five"),
            .init(source: .mic, start: 4, end: 10, text: "six seven eight nine ten"),
            .init(source: .mic, start: 10, end: 20, text: "alpha beta gamma delta epsilon zeta eta theta iota kappa"),
        ])
        #expect(Self.plan(Self.oldRoom, segments: segments) == .success(.segments(segments)))
    }

    @Test("segments.json that no longer matches an edited transcript: split the saved lines instead")
    func editedWithSegmentsSplitsLines() throws {
        let segments = SessionSegments(segments: [.init(source: .mic, start: 0, end: 4, text: "other words")])
        guard case .lines = try Self.plan(Self.oldRoom, segments: segments).get() else {
            Issue.record("expected the split plan")
            return
        }
    }

    // MARK: - Run: split of old lines

    @Test("An old room meeting: lines split where the voice changes, words spread over the speech time")
    func splitsAtVoiceChange() async throws {
        let plan = try Self.plan(Self.oldRoom).get()
        let result = try await Self.fix(
            plan,
            offset: 0,
            Self.voices([(0, 5, "Speaker 0"), (5, 15, "Speaker 1"), (15, 20, "Speaker 0")])
        )
        #expect(result.map(\.speaker) == ["Speaker 0", "Speaker 1", "Speaker 1", "Speaker 0"])
        #expect(result.map(\.text) == [
            "one two three four five", "six seven eight nine ten",
            "alpha beta gamma delta epsilon", "zeta eta theta iota kappa",
        ])
        #expect(result.allSatisfy { $0.source == .mic })
        let text = TranscriptFormatter.formatDual(result)
        #expect(TranscriptFormatter.parse(text).map(\.speaker) == ["Speaker 0", "Speaker 1", "Speaker 0"])
    }

    @Test("A voice change for one or two words does not cut the line")
    func shortPieceJoinsNeighbor() async throws {
        let plan = try Self.plan("[00:00 -> 00:10] You: one two three four five six seven eight nine ten").get()
        let result = try await Self.fix(
            plan,
            offset: 0,
            Self.voices([(0, 4.5, "Speaker 0"), (4.5, 5.5, "Speaker 1"), (5.5, 10, "Speaker 0")])
        )
        #expect(result.map(\.speaker) == ["Speaker 0"])
        #expect(result.first?.text == "one two three four five six seven eight nine ten")
    }

    @Test("Silence in a line: the words go on the speech time only")
    func silenceIsSkipped() async throws {
        let plan = try Self.plan("[00:00 -> 00:20] You: one two three four five six seven eight nine ten").get()
        // Speech 0–2 s and 12–20 s: the first 2 of 10 seconds of speech hold the first words.
        let result = try await Self.fix(
            plan,
            offset: 0,
            Self.voices([(0, 5, "Speaker 0"), (12, 20, "Speaker 1")])
        )
        #expect(result.map(\.speaker) == ["Speaker 0", "Speaker 1"])
        #expect(result.last?.start ?? 0 >= 12, "the second voice starts when it speaks, not in the silence")
    }

    @Test("The microphone offset moves the diarizer's times onto the timeline")
    func micOffset() async throws {
        let plan = try Self.plan(Self.oldRoom).get()
        let result = try await Self.fix(plan, offset: 10, Self.voices([(0, 10, "Speaker 1")]))
        #expect(result.first?.speaker == "Speaker 1", "the first line is before the mic file: nearest voice")
        #expect(result.last?.speaker == "Speaker 1")
    }

    @Test("A call: Them lines stay; one voice at the microphone stays You")
    func callKeepsThemAndYou() async throws {
        let call = "[00:00 -> 00:05] You: one two three four\n[00:05 -> 00:09] Them: hello from the other side"
        let plan = try Self.plan(call).get()
        let single = try await Self.fix(plan, offset: 0, Self.voices([(0, 5, "Speaker 0")]))
        #expect(single.map(\.speaker) == ["You", "Them"])
        #expect(single.last?.source == .sys)

        let two = try await Self.fix(
            plan,
            offset: 0,
            Self.voices([(0, 2.5, "Speaker 0"), (2.5, 5, "Speaker 1")])
        )
        #expect(two.map(\.speaker) == ["Speaker 1", "Them"], "a short first piece joins the piece after it")
    }

    @Test("A diarizer that finds nobody fails, so nothing changes")
    func noVoicesFails() async throws {
        let plan = try Self.plan(Self.oldRoom).get()
        await #expect(throws: SpeakerFix.FixError.noVoices) {
            try await SpeakerFix.run(plan, micURL: Self.micURL, micOffset: 0, options: Self.options) { _, _ in [] }
        }
    }

    // MARK: - Run: exact from segments.json

    @Test("From segments.json: the same labels as a new transcription with separation on")
    func exactMatchesNewTranscription() async throws {
        let mic = [
            TranscriptSegment(start: 0, end: 4, text: "one two three four five"),
            TranscriptSegment(start: 4, end: 10, text: "six seven eight nine ten"),
        ]
        let sys = [TranscriptSegment(start: 3, end: 6, text: "hello there")]
        let diarizer = Self.voices([(0, 4, "Speaker 0"), (4, 10, "Speaker 1")])
        let timing = DualSourceTranscriber.TimingInfo(micStartEpoch: 100.5, sysStartEpoch: 100)
        var withSeparation = Self.options
        withSeparation.diarizeMic = true
        let fresh = try await DualSourceTranscriber.labelAndMerge(
            micSegments: mic,
            sysSegments: sys,
            micURL: Self.micURL,
            timing: timing,
            options: withSeparation,
            diarize: diarizer
        )
        let file = try #require(TranscriptFormatter.sourceSegments(fresh))
        let transcript = TranscriptFormatter.formatDual(fresh)

        let plan = try SpeakerFix.plan(
            transcript: transcript,
            segments: file,
            hasMicAudio: true,
            selfLabel: "You"
        ).get()
        #expect(plan == .segments(file))
        let fixed = try await SpeakerFix.run(
            plan, micURL: Self.micURL, micOffset: 0.5, options: Self.options, diarize: diarizer
        )
        #expect(TranscriptFormatter.formatDual(fixed) == transcript)
    }
}
