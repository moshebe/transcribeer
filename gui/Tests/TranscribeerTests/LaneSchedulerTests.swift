import Foundation
import Testing
@testable import TranscribeerApp

/// The rules that decide which queued job starts.
struct LaneSchedulerTests {
    private typealias Candidate = LaneScheduler.Candidate

    private func candidate(
        _ session: String,
        _ lane: ProcessingLane,
        owns: Bool = false,
    ) -> Candidate {
        Candidate(id: UUID(), session: "/s/\(session)", lane: lane, ownsSession: owns)
    }

    private func decide(
        _ candidates: [Candidate],
        occupied: [ProcessingLane: Int] = [:],
        busy: Set<String> = [],
        recording: Bool = false,
        limits: ConcurrencyLimits = .init(),
    ) -> LaneScheduler.Decision {
        LaneScheduler.decide(
            candidates: candidates,
            occupied: occupied,
            busySessions: Set(busy.map { "/s/\($0)" }),
            recordingActive: recording,
            limits: limits,
        )
    }

    // MARK: - Lane limits

    @Test("Each lane starts at most its limit", arguments: [
        (ProcessingLane.apiTranscription, 2),
        (.apiSummary, 3),
        (.subscriptionTranscription, 1),
        (.subscriptionSummary, 2),
        (.local, 1),
    ])
    func laneLimit(lane: ProcessingLane, expected: Int) {
        let jobs = (0..<8).map { candidate("\($0)", lane) }
        let decision = decide(jobs)
        #expect(decision.granted == Array(jobs.prefix(expected).map(\.id)))
        #expect(decision.blocked.values.allSatisfy { $0 == .laneFull })
    }

    @Test("Places already in use count against the limit")
    func occupiedPlaces() {
        let jobs = [candidate("a", .apiTranscription), candidate("b", .apiTranscription)]
        let decision = decide(jobs, occupied: [.apiTranscription: 1])
        #expect(decision.granted == [jobs[0].id])
        #expect(decision.blocked[jobs[1].id] == .laneFull)
    }

    @Test("The limit follows the settings")
    func customLimits() {
        var limits = ConcurrencyLimits()
        limits.apiTranscriptions = 5
        let jobs = (0..<8).map { candidate("\($0)", .apiTranscription) }
        #expect(decide(jobs, limits: limits).granted.count == 5)
    }

    @Test("Transcription and summary on this Mac share one place")
    func localLaneIsShared() {
        let jobs = [candidate("a", .local), candidate("b", .local)]
        let decision = decide(jobs)
        #expect(decision.granted == [jobs[0].id])
        #expect(decide([candidate("c", .local)], occupied: [.local: 1]).granted.isEmpty)
    }

    // MARK: - No overtaking problems

    @Test("A full lane does not block a later job of another lane")
    func fullLaneDoesNotBlockOtherLane() {
        let jobs = [
            candidate("a", .subscriptionTranscription),
            candidate("b", .subscriptionTranscription),
            candidate("c", .apiSummary),
        ]
        let decision = decide(jobs)
        #expect(decision.granted == [jobs[0].id, jobs[2].id])
        #expect(decision.blocked[jobs[1].id] == .laneFull)
    }

    @Test("Within a lane the oldest job starts first")
    func oldestFirst() {
        let jobs = (0..<3).map { candidate("\($0)", .subscriptionTranscription) }
        #expect(decide(jobs).granted == [jobs[0].id])
    }

    @Test("A busy session does not block a later job of the same lane")
    func busySessionDoesNotBlockLane() {
        let jobs = [candidate("a", .apiTranscription), candidate("b", .apiTranscription)]
        let decision = decide(jobs, busy: ["a"])
        #expect(decision.granted == [jobs[1].id])
        #expect(decision.blocked[jobs[0].id] == .sessionBusy)
    }

    // MARK: - Same session

    @Test("Two jobs for one session never start together")
    func sameSessionExclusion() {
        let jobs = [candidate("a", .apiTranscription), candidate("a", .apiSummary)]
        let decision = decide(jobs)
        #expect(decision.granted == [jobs[0].id])
        #expect(decision.blocked[jobs[1].id] == .sessionBusy)
    }

    @Test("A summary waits for its transcript even when the transcription cannot start")
    func summaryWaitsForWaitingTranscript() {
        let jobs = [candidate("a", .apiTranscription), candidate("a", .apiSummary)]
        let decision = decide(jobs, occupied: [.apiTranscription: 2])
        #expect(decision.granted.isEmpty)
        #expect(decision.blocked[jobs[0].id] == .laneFull)
        #expect(decision.blocked[jobs[1].id] == .sessionBusy)
    }

    @Test("A running job moving to its summary keeps its own session")
    func runningJobOwnsItsSession() {
        let next = candidate("a", .apiSummary, owns: true)
        #expect(decide([next], busy: ["a"]).granted == [next.id])
    }

    // MARK: - Recording

    @Test("Work on this Mac waits for the recording while cloud work starts")
    func localWaitsForRecording() {
        let jobs = [candidate("a", .local), candidate("b", .apiTranscription), candidate("c", .subscriptionSummary)]
        let decision = decide(jobs, recording: true)
        #expect(decision.granted == [jobs[1].id, jobs[2].id])
        #expect(decision.blocked[jobs[0].id] == .recording)
    }

    @Test("A local summary between stages also waits for the recording")
    func localNextStageWaitsForRecording() {
        let next = candidate("a", .local, owns: true)
        #expect(decide([next], busy: ["a"], recording: true).blocked[next.id] == .recording)
    }
}

/// Lanes of each backend and the limits' ranges.
struct ConcurrencyLimitsTests {
    @Test("Backends map to their lanes")
    func lanes() {
        #expect(ProcessingLane.transcription(.whisperkit) == .local)
        #expect(ProcessingLane.transcription(.tinyasr) == .local)
        #expect(ProcessingLane.transcription(.speechAnalyzer) == .local)
        #expect(ProcessingLane.transcription(.openai) == .apiTranscription)
        #expect(ProcessingLane.transcription(.gemini) == .apiTranscription)
        #expect(ProcessingLane.transcription(.geminiSubscription) == .subscriptionTranscription)
        #expect(ProcessingLane.summary(.ollama) == .local)
        #expect(ProcessingLane.summary(.openai) == .apiSummary)
        #expect(ProcessingLane.summary(.anthropic) == .apiSummary)
        #expect(ProcessingLane.summary(.gemini) == .apiSummary)
        #expect(ProcessingLane.summary(.claudeSubscription) == .subscriptionSummary)
        #expect(ProcessingLane.summary(.codexSubscription) == .subscriptionSummary)
        #expect(ProcessingLane.summary(.cursorSubscription) == .subscriptionSummary)
    }

    @Test("Defaults: 2 and 3 with an API key, 1 and 2 with a subscription")
    func defaults() {
        let limits = ConcurrencyLimits()
        #expect(limits.limit(for: .apiTranscription) == 2)
        #expect(limits.limit(for: .apiSummary) == 3)
        #expect(limits.limit(for: .subscriptionTranscription) == 1)
        #expect(limits.limit(for: .subscriptionSummary) == 2)
        #expect(limits.limit(for: .local) == 1)
    }

    private func limits(_ apiT: Int, _ apiS: Int, _ subT: Int, _ subS: Int) -> ConcurrencyLimits {
        ConcurrencyLimits(
            apiTranscriptions: apiT,
            apiSummaries: apiS,
            subscriptionTranscriptions: subT,
            subscriptionSummaries: subS,
        )
    }

    @Test("Values out of range are clamped")
    func clamping() {
        let low = limits(0, -3, 0, 0)
        #expect(low.clamped == limits(1, 1, 1, 1))
        let high = limits(9, 7, 5, 4)
        #expect(high.clamped == limits(6, 6, 2, 3))
        #expect(high.limit(for: .apiTranscription) == 6)
    }
}
